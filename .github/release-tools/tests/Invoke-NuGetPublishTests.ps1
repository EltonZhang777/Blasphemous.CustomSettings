#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$releaseDirectory = Split-Path -Parent $PSScriptRoot
$projectFile = Join-Path $repositoryRoot 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

foreach ($helper in @(
    'Invoke-NativeProcess.ps1',
    'ReleaseVersion.ps1',
    'ReleaseArtifacts.ps1',
    'ReleaseNuGet.ps1'
)) {
    . (Join-Path $releaseDirectory $helper)
}

$script:assertions = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
    $script:assertions++
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -is [string] -or $Actual -is [string]) {
        $same = [string]::Equals([string]$Actual, [string]$Expected, [StringComparison]::Ordinal)
    } else {
        $same = $Expected.Equals($Actual)
    }
    if (-not $same) {
        throw "Assertion failed: $Message. Expected <$Expected>, actual <$Actual>."
    }
    $script:assertions++
}

function Assert-Match {
    param([string]$Actual, [string]$Pattern, [string]$Message)
    if ($Actual -notmatch $Pattern) {
        throw "Assertion failed: $Message. <$Actual> does not match /$Pattern/."
    }
    $script:assertions++
}

function Assert-NoSentinel {
    param([AllowNull()][string]$Text, [string]$Sentinel, [string]$Message)
    $contains = $null -ne $Text -and $Text.IndexOf($Sentinel, [StringComparison]::Ordinal) -ge 0
    Assert-True (-not $contains) $Message
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)
    try {
        & $Action | Out-Null
    } catch {
        $exceptionMessage = $_.Exception.Message
        Assert-Match $exceptionMessage $Pattern $Message
        return $exceptionMessage
    }
    throw "Assertion failed: $Message. Expected an exception matching /$Pattern/."
}

function Write-ZipEntry {
    param(
        [Parameter(Mandatory)][IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][byte[]]$Bytes
    )
    $entry = $Archive.CreateEntry($Name)
    $stream = $entry.Open()
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function New-NuGetPackageFixture {
    param(
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Version
    )
    $directory = Join-Path $Parent ('downloaded-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($directory)
    $packagePath = Join-Path $directory (Get-ExpectedPackageFileName -Version $Version)
    $pluginBytes = [Text.Encoding]::UTF8.GetBytes("synthetic plugin bytes for $Version")
    $documentationBytes = [Text.Encoding]::UTF8.GetBytes(@"
<?xml version="1.0"?>
<doc>
    <assembly>
        <name>CustomSettings</name>
    </assembly>
    <members>
        <member name="T:Synthetic.NuGetFixture">
            <summary>Synthetic generated documentation for publisher tests.</summary>
        </member>
    </members>
</doc>
"@)
    $nuspec = @"
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
  <metadata>
    <id>Blasphemous.CustomSettings</id>
    <version>$Version</version>
    <title>Custom Settings</title>
    <authors>NewbieElton</authors>
    <dependencies>
      <group targetFramework=".NETFramework3.5">
        <dependency id="Blasphemous.GameLibs" version="4.0.67" exclude="Build,Analyzers" />
        <dependency id="Blasphemous.ModdingAPI" version="3.0.1" exclude="Build,Analyzers" />
        <dependency id="Blasphemous.NewbieEltonLibs" version="0.2.1" exclude="Build,Analyzers" />
      </group>
    </dependencies>
  </metadata>
</package>
"@
    $package = [IO.Compression.ZipFile]::Open($packagePath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        Write-ZipEntry $package 'Blasphemous.CustomSettings.nuspec' ([Text.Encoding]::UTF8.GetBytes($nuspec))
        Write-ZipEntry $package 'lib/net35/CustomSettings.dll' $pluginBytes
        Write-ZipEntry $package 'lib/net35/CustomSettings.xml' $documentationBytes
        Write-ZipEntry $package '_rels/.rels' ([Text.Encoding]::UTF8.GetBytes('<Relationships />'))
        Write-ZipEntry $package '[Content_Types].xml' ([Text.Encoding]::UTF8.GetBytes('<Types />'))
        Write-ZipEntry $package 'package/services/metadata/core-properties/nuget.psmdcp' ([Text.Encoding]::UTF8.GetBytes('<coreProperties />'))
    } finally {
        $package.Dispose()
    }
    [pscustomobject]@{
        Directory = $directory
        PackagePath = $packagePath
        Sha256 = Get-ReleaseFileSha256 -LiteralPath $packagePath
    }
}

function New-FakeDotNetPush {
    param(
        [AllowNull()]$Response,
        [switch]$ReturnNull
    )
    $state = [pscustomobject]@{
        Calls = [System.Collections.Generic.List[object]]::new()
        ApiKeyWasPresent = $false
    }
    $invoker = {
        param([string[]]$Arguments)
        $state.Calls.Add([string[]]$Arguments)
        $state.ApiKeyWasPresent = -not [string]::IsNullOrEmpty($env:NUGET_API_KEY)
        if ($ReturnNull) { return $null }
        return $Response
    }.GetNewClosure()
    [pscustomobject]@{ State = $state; Invoker = $invoker }
}

$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-nuget-publish-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)
$packageParent = Join-Path $testTemp 'packages'
[void][IO.Directory]::CreateDirectory($packageParent)
$apiKeySentinel = 'fake-short-lived-oidc-key-sentinel-4d0c9b4f-DO-NOT-LEAK'
$usernameSentinel = 'fake-nuget-profile-sentinel-7a2e1c'
$null = Remove-Item Env:NUGET_API_KEY -ErrorAction SilentlyContinue

# Captured from a disposable local loopback probe against dotnet SDK 10.0.401.
# These are fake invoker responses for local tests, not observations of nuget.org.
$pushedStdout = @"
Pushing Blasphemous.CustomSettings.1.2.3.nupkg to 'https://api.nuget.org/v3/index.json'...
  PUT https://api.nuget.org/v3/index.json
  Created https://api.nuget.org/v3/index.json 4ms
Your package was pushed.
"@
$duplicateStdout = @"
Pushing Blasphemous.CustomSettings.1.2.3.nupkg to 'https://api.nuget.org/v3/index.json'...
  PUT https://api.nuget.org/v3/index.json
  Conflict https://api.nuget.org/v3/index.json 58ms
Package 'C:\agent\_work\release\artifacts\release\package\Blasphemous.CustomSettings.1.2.3.nupkg' already exists at feed 'https://api.nuget.org/v3/index.json'.
"@
$unauthorizedStdout = @"
Pushing Blasphemous.CustomSettings.1.2.3.nupkg to 'https://api.nuget.org/v3/index.json'...
  PUT https://api.nuget.org/v3/index.json
  Unauthorized https://api.nuget.org/v3/index.json 43ms
error: Response status code does not indicate success: 401 (Unauthorized).
"@
$forbiddenStdout = @"
Pushing Blasphemous.CustomSettings.1.2.3.nupkg to 'https://api.nuget.org/v3/index.json'...
  PUT https://api.nuget.org/v3/index.json
  Forbidden https://api.nuget.org/v3/index.json 54ms
error: Response status code does not indicate success: 403 (Forbidden).
"@
$serverErrorStdout = @"
Pushing Blasphemous.CustomSettings.1.2.3.nupkg to 'https://api.nuget.org/v3/index.json'...
  PUT https://api.nuget.org/v3/index.json
  InternalServerError https://api.nuget.org/v3/index.json 39ms
error: Response status code does not indicate success: 500 (Internal Server Error).
"@

try {
    Write-Host '[NuGet] absent username warns and skips without revealing configuration'
    foreach ($blank in @($null, '', '   ', "`t`r`n")) {
        $warnings = @()
        $configuration = Resolve-ReleaseNuGetConfiguration -UserName $blank -WarningVariable warnings -WarningAction SilentlyContinue
        Assert-True (-not $configuration.Enabled) 'null, empty, or whitespace username disables publication'
        Assert-Equal 1 @($warnings).Count 'missing configuration emits exactly one visible warning'
        $warningText = [string]($warnings | Select-Object -First 1)
        Assert-Match $warningText 'NUGET_USERNAME' 'skip warning names the missing configuration key'
        Assert-Match $warningText 'skipping the optional NuGet' 'skip warning names the skipped integration'
        Assert-Match $warningText 'No OIDC authentication or package push was attempted' 'skip warning states authentication and push did not run'
        Assert-Match $warningText 'GitHub draft was already prepared' 'skip warning describes successful draft work'
        Assert-Match $warningText 'no NuGet package was published or attached to the GitHub Release' 'skip warning states package was neither distributed nor attached'
        Assert-NoSentinel $warningText $usernameSentinel 'missing configuration warning contains no secret text'
    }

    Write-Host '[NuGet] configured username enables the gate without echoing it'
    $warnings = @()
    $configuration = Resolve-ReleaseNuGetConfiguration -UserName $usernameSentinel -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-True $configuration.Enabled 'a nonblank username enables optional publication'
    Assert-Equal 0 @($warnings).Count 'configured username produces no skip warning'
    $configJson = $configuration | ConvertTo-Json -Depth 4 -Compress
    Assert-Equal '{"Enabled":true}' $configJson 'configuration result exposes only a boolean'
    Assert-NoSentinel $configJson $usernameSentinel 'configuration result never carries the username'

    Write-Host '[NuGet] publisher validates the downloaded tag-derived package before any push'
    foreach ($case in @(
        @{ Version = '1.2.3'; Normalized = '1.2.3'; FileName = 'Blasphemous.CustomSettings.1.2.3.nupkg' },
        @{ Version = '1.2.3-rc.1'; Normalized = '1.2.3-rc.1'; FileName = 'Blasphemous.CustomSettings.1.2.3-rc.1.nupkg' },
        @{ Version = '1.2.3+build.1848'; Normalized = '1.2.3'; FileName = 'Blasphemous.CustomSettings.1.2.3.nupkg' },
        @{ Version = '2.0.0-rc.1+sha.abc'; Normalized = '2.0.0-rc.1'; FileName = 'Blasphemous.CustomSettings.2.0.0-rc.1.nupkg' }
    )) {
        $fixture = New-NuGetPackageFixture -Parent $packageParent -Version $case.Version
        Assert-Equal $case.FileName ([IO.Path]::GetFileName($fixture.PackagePath)) "fixture uses the expected normalized filename for $($case.Version)"
        $report = Test-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version $case.Version -ExpectedSha256 $fixture.Sha256
        Assert-Equal 'Blasphemous.CustomSettings' $report.PackageId "package identity is verified for $($case.Version)"
        Assert-Equal $case.Version $report.NuspecVersion "nuspec retains the raw tag-derived version $($case.Version)"
        Assert-Equal $case.Normalized $report.NormalizedVersion "normalized target version is reported for $($case.Version)"
        Assert-Equal $fixture.Sha256 $report.PackageSha256 "downloaded package digest matches the verified build for $($case.Version)"
        Assert-Equal 6 $report.PackageEntries.Count "package contains only the established NuGet entries for $($case.Version)"
    }

    $fixture = New-NuGetPackageFixture -Parent $packageParent -Version '1.2.3+build.1848'
    $otherSha = '0' * 64
    $null = Assert-Throws { Test-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $otherSha } 'SHA-256' 'downloaded nupkg digest mismatch is refused'
    $null = Assert-Throws { Test-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 'not-a-digest' } 'SHA-256' 'malformed expected digest is refused'
    $null = Assert-Throws { Test-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3' -ExpectedSha256 $fixture.Sha256 } 'nuspec version' 'raw nuspec version must equal the tag-derived release version even when normalized filenames collide'

    $extraDirectory = Join-Path $packageParent 'extra-download'
    [void][IO.Directory]::CreateDirectory($extraDirectory)
    $extraFixture = New-NuGetPackageFixture -Parent $packageParent -Version '1.2.3'
    Copy-Item -LiteralPath $extraFixture.PackagePath -Destination $extraDirectory
    [IO.File]::WriteAllText((Join-Path $extraDirectory 'notes.txt'), 'unexpected')
    $null = Assert-Throws { Test-ReleaseNuGetPackage -PackageDirectory $extraDirectory -Version '1.2.3' -ExpectedSha256 $extraFixture.Sha256 } 'exactly one downloaded NuGet package file' 'extra downloaded files are refused'

    $tampered = New-NuGetPackageFixture -Parent $packageParent -Version '1.2.3'
    $archive = [IO.Compression.ZipFile]::Open($tampered.PackagePath, [IO.Compression.ZipArchiveMode]::Update)
    try {
        Write-ZipEntry $archive 'lib/net35/Blasphemous.CustomSettings.Tests.dll' ([byte[]](1, 2, 3))
    } finally { $archive.Dispose() }
    $tamperedSha = Get-ReleaseFileSha256 -LiteralPath $tampered.PackagePath
    $null = Assert-Throws { Test-ReleaseNuGetPackage -PackageDirectory $tampered.Directory -Version '1.2.3' -ExpectedSha256 $tamperedSha } 'Unexpected package entries' 'even an internally consistent digest does not admit test content into the package'

    Write-Host '[NuGet] successful push uses only the observed signal, fixed nuget.org source, and environment credential'
    $env:NUGET_API_KEY = $apiKeySentinel
    $fixture = New-NuGetPackageFixture -Parent $packageParent -Version '1.2.3+build.1848'
    $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = 0; StdOut = $pushedStdout; StdErr = '' })
    $warnings = @()
    $result = Publish-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $fixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal 'Pushed' $result.Outcome 'exit zero with the observed pushed signal reports a real push'
    Assert-Equal 'Blasphemous.CustomSettings' $result.PackageId 'pushed result names package identity'
    Assert-Equal '1.2.3' $result.NormalizedVersion 'pushed result reports normalized target version'
    Assert-Equal '1.2.3+build.1848' $result.ReleaseVersion 'pushed result retains raw release version'
    Assert-Equal 'https://api.nuget.org/v3/index.json' $result.Source 'pushed result reports the fixed official source'
    Assert-Equal $fixture.Sha256 $result.PackageSha256 'pushed result reports the verified package digest'
    Assert-Equal 1 $fake.State.Calls.Count 'publish invokes dotnet nuget push exactly once'
    $capturedArguments = @($fake.State.Calls[0])
    Assert-Equal 7 $capturedArguments.Count 'push has only the expected fixed arguments'
    Assert-Equal 'nuget' $capturedArguments[0] 'invokes dotnet nuget'
    Assert-Equal 'push' $capturedArguments[1] 'invokes the push command'
    Assert-Equal $fixture.PackagePath $capturedArguments[2] 'pushes the exact verified downloaded package path'
    Assert-Equal '--source' $capturedArguments[3] 'sets a source explicitly'
    Assert-Equal 'https://api.nuget.org/v3/index.json' $capturedArguments[4] 'source is the fixed official HTTPS endpoint'
    Assert-Equal '--skip-duplicate' $capturedArguments[5] 'uses observed occupied-version behavior'
    Assert-Equal '--force-english-output' $capturedArguments[6] 'uses stable English tool signals'
    Assert-True ($fake.State.ApiKeyWasPresent) 'short-lived key is available to the child through the environment'
    Assert-True (-not (($capturedArguments -join ' ') -match 'api-key|insecure|fake-short-lived')) 'short-lived key and insecure or alternate source flags never enter argv'
    Assert-Equal 0 @($warnings).Count 'successful push emits no occupied-version warning'
    Assert-NoSentinel ($result | ConvertTo-Json -Depth 6 -Compress) $apiKeySentinel 'successful result never contains authentication material'

    Write-Host '[NuGet] occupied normalized versions warn and skip uniformly without claiming replacement or verification'
    $uniformWarnings = @()
    foreach ($version in @('1.2.3', '1.2.3+build.1', '1.2.3+build.1848', '1.2.3+sha.abc')) {
        $collisionFixture = New-NuGetPackageFixture -Parent $packageParent -Version $version
        $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = 0; StdOut = $duplicateStdout; StdErr = '' })
        $warnings = @()
        $result = Publish-ReleaseNuGetPackage -PackageDirectory $collisionFixture.Directory -Version $version -ExpectedSha256 $collisionFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
        Assert-Equal 'AlreadyExists' $result.Outcome "observed occupied signal reports AlreadyExists for $version"
        Assert-Equal '1.2.3' $result.NormalizedVersion "occupied result names normalized version for $version"
        Assert-Equal 1 $fake.State.Calls.Count "occupied version still attempted the single push for $version"
        Assert-Equal 1 @($warnings).Count "occupied version emits exactly one visible warning for $version"
        Assert-Equal 0 @($result.PSObject.Properties | Where-Object { $_.Name -match 'Log|StdOut|StdErr|Secret' }).Count 'occupied result carries no captured tool output or credential'
        $warningText = [string]$warnings[0]
        Assert-Match $warningText "NuGet package 'Blasphemous\.CustomSettings' version '1\.2\.3' already exists at nuget\.org" "warning names package ID and normalized version for $version"
        Assert-Match $warningText 'effective upload was skipped' "warning says effective upload was skipped for $version"
        Assert-Match $warningText 'existing package was not replaced' "warning states existing package was not replaced for $version"
        Assert-Match $warningText 'contents were not verified against this build' "warning states existing contents were not verified for $version"
        Assert-Match $warningText 'does not identify which tag or build' "warning does not guess the occupying tag or build for $version"
        Assert-NoSentinel $warningText $apiKeySentinel "occupied warning contains no authentication material for $version"
        $uniformWarnings += $warningText
        if ($version -eq '1.2.3') {
            $firstWarning = $warningText
            $sameTagWarning = $null
            $rerunResult = Publish-ReleaseNuGetPackage -PackageDirectory $collisionFixture.Directory -Version $version -ExpectedSha256 $collisionFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable sameTagWarning -WarningAction SilentlyContinue
            Assert-Equal 'AlreadyExists' $rerunResult.Outcome 'same-tag rerun is also an occupied warning-and-skip'
            Assert-Equal $firstWarning ([string]$sameTagWarning[0]) 'same-tag rerun produces the same honest warning'
        }
    }
    Assert-Equal 1 @($uniformWarnings | Sort-Object -Unique).Count 'stable versions colliding through build-metadata normalization produce identical warnings'
    $aliasMetadata = Resolve-ReleaseMetadata -Tag 'v1.2.3' -ProjectFile $projectFile
    Assert-Equal '1.2.3' $aliasMetadata.Version 'v-prefixed alias resolves to the same release version'
    $aliasFixture = New-NuGetPackageFixture -Parent $packageParent -Version $aliasMetadata.Version
    $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = 0; StdOut = $duplicateStdout; StdErr = '' })
    $warnings = @()
    $null = Publish-ReleaseNuGetPackage -PackageDirectory $aliasFixture.Directory -Version $aliasMetadata.Version -ExpectedSha256 $aliasFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal $uniformWarnings[0] ([string]$warnings[0]) 'alias tag and plain tag receive the identical occupied-version warning'

    $prereleaseVersion = '2.0.0-rc.1+build.7'
    $prereleaseFixture = New-NuGetPackageFixture -Parent $packageParent -Version $prereleaseVersion
    $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = 0; StdOut = $duplicateStdout; StdErr = '' })
    $warnings = @()
    $result = Publish-ReleaseNuGetPackage -PackageDirectory $prereleaseFixture.Directory -Version $prereleaseVersion -ExpectedSha256 $prereleaseFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal 'AlreadyExists' $result.Outcome 'prerelease follows the same occupied-version path'
    Assert-Match ([string]$warnings[0]) "version '2\.0\.0-rc\.1' already exists at nuget\.org" 'prerelease warning names the normalized prerelease version'
    Assert-True (([string]$warnings[0] -cnotmatch '2\.0\.0-rc\.1\+build\.7')) 'prerelease warning omits build metadata from the normalized target identity'

    $stderrDuplicate = [pscustomobject]@{ ExitCode = 0; StdOut = 'Pushing package...'; StdErr = $duplicateStdout }
    $fake = New-FakeDotNetPush -Response $stderrDuplicate
    $warnings = @()
    $result = Publish-ReleaseNuGetPackage -PackageDirectory $aliasFixture.Directory -Version '1.2.3' -ExpectedSha256 $aliasFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal 'AlreadyExists' $result.Outcome 'observed occupied marker is recognized on either captured stream'
    Assert-Equal 1 @($warnings).Count 'stderr duplicate still yields one visible warning'

    Write-Host '[NuGet] authentication, transport, non-duplicate, and indeterminate outcomes fail visibly'
    function Assert-PushFailure {
        param(
            [string]$Label,
            [int]$ExitCode,
            [AllowNull()][string]$StdOut,
            [AllowNull()][string]$StdErr,
            [string]$Pattern,
            [switch]$Indeterminate
        )
        $failureFixture = New-NuGetPackageFixture -Parent $packageParent -Version '1.2.3-rc.1'
        $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = $ExitCode; StdOut = $StdOut; StdErr = $StdErr })
        $warnings = @()
        $caught = $null
        try {
            Publish-ReleaseNuGetPackage -PackageDirectory $failureFixture.Directory -Version '1.2.3-rc.1' -ExpectedSha256 $failureFixture.Sha256 -DotNetInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        } catch {
            $caught = $_
        }
        Assert-True ($null -ne $caught) "$Label fails instead of returning success"
        Assert-Match $caught.Exception.Message $Pattern "$Label reports the real failure"
        Assert-Equal 1 $fake.State.Calls.Count "$Label made the one attempted push before failing"
        Assert-Equal 0 @($warnings).Count "$Label never becomes a warning-only occupied skip"
        Assert-NoSentinel $caught.Exception.Message $apiKeySentinel "$Label error output does not expose the short-lived key"
        if (-not $Indeterminate) {
            Assert-Match $caught.Exception.Message 'not treated as an occupied version' "$Label explicitly refuses to call the failure occupied"
        }
        return $caught.Exception.Message
    }

    $null = Assert-PushFailure -Label '401 authentication failure' -ExitCode 1 -StdOut $unauthorizedStdout -StdErr '' -Pattern '(?s)exit code 1.*401'
    $null = Assert-PushFailure -Label '403 authorization failure' -ExitCode 1 -StdOut $forbiddenStdout -StdErr '' -Pattern '(?s)exit code 1.*403'
    $null = Assert-PushFailure -Label 'network failure' -ExitCode 1 -StdOut '' -StdErr 'Unable to load the service index for source https://api.nuget.org/v3/index.json. An error occurred while sending the request.' -Pattern 'Unable to load the service index|sending the request'
    $null = Assert-PushFailure -Label '500 server failure' -ExitCode 1 -StdOut $serverErrorStdout -StdErr '' -Pattern '(?s)exit code 1.*500'
    $null = Assert-PushFailure -Label 'duplicate-looking text with nonzero exit' -ExitCode 1 -StdOut $duplicateStdout -StdErr '' -Pattern 'exit code 1'
    $null = Assert-PushFailure -Label 'exit zero with neither observed signal' -ExitCode 0 -StdOut 'Pushing package... some unknown completion text' -StdErr '' -Pattern 'neither the observed pushed signal nor the observed occupied-version signal' -Indeterminate
    $null = Assert-PushFailure -Label 'exit zero with empty output' -ExitCode 0 -StdOut '' -StdErr '' -Pattern 'neither the observed pushed signal nor the observed occupied-version signal' -Indeterminate
    $bothSignals = "$duplicateStdout`nYour package was pushed.`n"
    $null = Assert-PushFailure -Label 'exit zero with both observed signals' -ExitCode 0 -StdOut $bothSignals -StdErr '' -Pattern 'both' -Indeterminate
    $leakyError = Assert-PushFailure -Label 'failure output containing authentication material' -ExitCode 1 -StdOut '' -StdErr "error: authentication failed using key $apiKeySentinel" -Pattern 'authentication failed using key \[REDACTED\]'
    Assert-NoSentinel $leakyError $apiKeySentinel 'captured tool output is redacted before it reaches the failure message'
    Assert-Match $leakyError '\[REDACTED\]' 'redaction marker makes the sanitization visible'

    $nullResponseFake = New-FakeDotNetPush -Response $null -ReturnNull
    $nullWarnings = @()
    $nullCaught = $null
    try {
        Publish-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $fixture.Sha256 -DotNetInvoker $nullResponseFake.Invoker -WarningVariable nullWarnings -WarningAction SilentlyContinue | Out-Null
    } catch { $nullCaught = $_ }
    Assert-True ($null -ne $nullCaught) 'missing invoker result fails the publication'
    Assert-Match $nullCaught.Exception.Message 'returned no result|outcome is unknown' 'missing invoker result is not treated as success or occupied'
    Assert-Equal 1 $nullResponseFake.State.Calls.Count 'null result occurs after one attempted push'
    Assert-Equal 0 @($nullWarnings).Count 'null invoker result emits no occupied warning'

    Write-Host '[NuGet] missing credentials or invalid artifacts stop before invoking dotnet'
    $fake = New-FakeDotNetPush -Response ([pscustomobject]@{ ExitCode = 0; StdOut = $pushedStdout; StdErr = '' })
    Remove-Item Env:NUGET_API_KEY -ErrorAction SilentlyContinue
    $null = Assert-Throws { Publish-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $fixture.Sha256 -DotNetInvoker $fake.Invoker } 'NUGET_API_KEY is empty|short-lived OIDC API key' 'empty login output fails before push'
    Assert-Equal 0 $fake.State.Calls.Count 'missing short-lived key makes no push invocation'
    $env:NUGET_API_KEY = '   '
    $null = Assert-Throws { Publish-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $fixture.Sha256 -DotNetInvoker $fake.Invoker } 'NUGET_API_KEY is empty|short-lived OIDC API key' 'whitespace login output fails before push'
    Assert-Equal 0 $fake.State.Calls.Count 'whitespace short-lived key makes no push invocation'
    $env:NUGET_API_KEY = $apiKeySentinel
    $null = Assert-Throws { Publish-ReleaseNuGetPackage -PackageDirectory $fixture.Directory -Version '1.2.3+build.1848' -ExpectedSha256 $otherSha -DotNetInvoker $fake.Invoker } 'SHA-256' 'tampered artifact digest fails before push'
    Assert-Equal 0 $fake.State.Calls.Count 'digest mismatch makes no push invocation'
    $null = Assert-Throws { Publish-ReleaseNuGetPackage -PackageDirectory $tampered.Directory -Version '1.2.3' -ExpectedSha256 $tamperedSha -DotNetInvoker $fake.Invoker } 'Unexpected package entries' 'package with test content fails publisher revalidation before push'
    Assert-Equal 0 $fake.State.Calls.Count 'unexpected package contents make no push invocation'
    $null = Assert-Throws { Publish-ReleaseNuGetPackage -PackageDirectory $extraDirectory -Version '1.2.3' -ExpectedSha256 $extraFixture.Sha256 -DotNetInvoker $fake.Invoker } 'exactly one downloaded NuGet package file' 'extra downloaded file fails before push'
    Assert-Equal 0 $fake.State.Calls.Count 'extra downloaded file makes no push invocation'

    Write-Host '[NuGet] fixed source and duplicate marker are not caller-overridable'
    Assert-Equal 'https://api.nuget.org/v3/index.json' (Get-ReleaseNuGetSource) 'helper exposes only the fixed official source'
    Assert-True ((Get-ReleaseNuGetSource) -is [string]) 'helper source is a plain string'

    Write-Host "PASS: $script:assertions assertions."
} finally {
    Remove-Item Env:NUGET_API_KEY -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testTemp) {
        Remove-Item -LiteralPath $testTemp -Recurse -Force
    }
}
