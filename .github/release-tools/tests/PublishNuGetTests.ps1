#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'Publish-NuGetPackage.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ("dsh-publish-tests-" + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$secret = 'nuget-test-secret-value-that-must-not-leak'
$pushedLine = 'Your package was pushed.'
$feed = 'https://api.nuget.org/v3/index.json'
$savedKey = [Environment]::GetEnvironmentVariable('NUGET_API_KEY', 'Process')
[Environment]::SetEnvironmentVariable('NUGET_API_KEY', $secret, 'Process')

function New-TestPackage {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [string]$Id = 'Blasphemous.CustomSettings',
        [string]$Version = '1.2.3',
        [string]$FileName,
        [string]$NuspecId,
        [string[]]$ExtraNuspecNames = @(),
        [switch]$NoRootNuspec,
        [switch]$NotAZip
    )
    $directoryPath = Join-Path $root $Directory
    $content = Join-Path $directoryPath 'content'
    [void][IO.Directory]::CreateDirectory($content)
    if ([string]::IsNullOrEmpty($FileName)) { $FileName = "$Id.$Version.nupkg" }
    $path = Join-Path $directoryPath $FileName
    if ($NotAZip) {
        [IO.File]::WriteAllText($path, 'not a zip archive')
        return $path
    }
    $effectiveId = if ($PSBoundParameters.ContainsKey('NuspecId')) { $NuspecId } else { $Id }
    $nuspec = '<?xml version="1.0" encoding="utf-8"?><package><metadata><id>' + $effectiveId + '</id><version>' + $Version + '</version><authors>tests</authors><description>fixture</description></metadata></package>'
    if (-not $NoRootNuspec) { [IO.File]::WriteAllText((Join-Path $content "$Id.nuspec"), $nuspec) }
    for ($i = 0; $i -lt $ExtraNuspecNames.Count; $i++) {
        $extraPath = Join-Path $content $ExtraNuspecNames[$i]
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($extraPath))
        [IO.File]::WriteAllText($extraPath, $nuspec)
    }
    $payload = Join-Path $content 'lib'
    [void][IO.Directory]::CreateDirectory($payload)
    [IO.File]::WriteAllText((Join-Path $payload 'fixture.dll'), 'fixture payload')
    [IO.Compression.ZipFile]::CreateFromDirectory($content, $path)
    return $path
}

function Assert-SanitizedFailure {
    param([Parameter(Mandatory)][scriptblock]$Action, [Parameter(Mandatory)][string]$Pattern, [Parameter(Mandatory)][string]$Message)
    $caughtMessage = $null
    try { & $Action } catch { $caughtMessage = $_.Exception.Message }
    Assert-True ($null -ne $caughtMessage) "$Message (expected an exception)"
    if ($null -eq $caughtMessage) { return }
    Assert-Match $caughtMessage $Pattern $Message
    Assert-True ($caughtMessage.IndexOf($secret, [StringComparison]::Ordinal) -lt 0) "$Message must not expose the API key"
}

try {
    'authentication is checked before inspecting the package or invoking dotnet'
    $invoked = $false
    $invoker = { param([string[]]$Arguments) $script:wasInvoked = $true }
    foreach ($missingKey in @($null, '', " `t`r`n")) {
        $script:wasInvoked = $false
        Invoke-WithEnvironment @{ NUGET_API_KEY = $missingKey } {
            Assert-Throws { Publish-NuGetPackage -PackagePath (Join-Path $root 'does-not-exist.nupkg') -DotNetInvoker $invoker } 'NUGET_API_KEY is empty' 'missing or blank API key fails before package work'
        }
        Assert-True (-not $script:wasInvoked) 'missing or blank API key never invokes dotnet'
    }

    'package identity comes only from one root nuspec and the normalized filename version'
    $validPath = New-TestPackage -Directory 'valid' -Version '2.4.6-rc.1'
    $identity = Read-NuGetIdentity -PackagePath $validPath
    Assert-Equal 'Blasphemous.CustomSettings' $identity.PackageId 'nuspec supplies the package ID'
    Assert-Equal '2.4.6-rc.1' $identity.NormalizedVersion 'filename supplies the normalized target version'
    Assert-Equal ([IO.Path]::GetFullPath($validPath)) $identity.PackagePath 'identity keeps the full package path'
    Assert-Equal 'Blasphemous.CustomSettings.2.4.6-rc.1.nupkg' $identity.FileName 'identity keeps the filename'

    $badPackages = @(
        @{ Path = (Join-Path $root 'missing.nupkg'); Pattern = 'was not found' },
        @{ Path = (New-TestPackage -Directory 'notzip' -NotAZip); Pattern = 'archive|Central Directory' },
        @{ Path = (New-TestPackage -Directory 'two-nuspecs' -ExtraNuspecNames @('other.nuspec')); Pattern = 'Expected exactly one root nuspec.*found 2' },
        @{ Path = (New-TestPackage -Directory 'nested-only' -NoRootNuspec -ExtraNuspecNames @('nested\inner.nuspec')); Pattern = 'Expected exactly one root nuspec.*found 0' },
        @{ Path = (New-TestPackage -Directory 'bad-id' -Id 'bad id' -NuspecId 'bad id'); Pattern = 'not a valid package identity' },
        @{ Path = (New-TestPackage -Directory 'id-case' -FileName 'blasphemous.customsettings.1.2.3.nupkg'); Pattern = 'does not start' },
        @{ Path = (New-TestPackage -Directory 'id-mismatch' -NuspecId 'Other.Package' -FileName 'Blasphemous.CustomSettings.1.2.3.nupkg'); Pattern = 'does not start' },
        @{ Path = (New-TestPackage -Directory 'extension' -FileName 'Blasphemous.CustomSettings.1.2.3.nupkg.tmp'); Pattern = 'does not start' },
        @{ Path = (New-TestPackage -Directory 'short-version' -FileName 'Blasphemous.CustomSettings.1.2.nupkg'); Pattern = 'normalized SemVer' },
        @{ Path = (New-TestPackage -Directory 'core-zero' -FileName 'Blasphemous.CustomSettings.01.2.3.nupkg'); Pattern = 'normalized SemVer' },
        @{ Path = (New-TestPackage -Directory 'numeric-prerelease-zero' -FileName 'Blasphemous.CustomSettings.1.2.3-01.nupkg'); Pattern = 'normalized SemVer' },
        @{ Path = (New-TestPackage -Directory 'uppercase-extension' -FileName 'Blasphemous.CustomSettings.1.2.3.NUPKG'); Pattern = 'does not start' },
        @{ Path = (New-TestPackage -Directory 'unicode-digit' -FileName "Blasphemous.CustomSettings.$([char]0x0661).2.3.nupkg"); Pattern = 'normalized SemVer' }
    )
    foreach ($bad in $badPackages) {
        $script:wasInvoked = $false
        Invoke-WithEnvironment @{ NUGET_API_KEY = $secret } {
            Assert-Throws { Publish-NuGetPackage -PackagePath $bad.Path -DotNetInvoker $invoker } $bad.Pattern 'invalid package identity fails before dotnet'
        }
        Assert-True (-not $script:wasInvoked) 'invalid package identity never invokes dotnet'
    }

    'the exact observed success line yields Pushed and sends the fixed feed with duplicate and localization flags'
    $capturedArgs = $null
    $capturedWarning = $null
    $response = [pscustomobject]@{ ExitCode = 0; StdOut = "$pushedLine`r`n"; StdErr = '' }
    $pushInvoker = { param([string[]]$Arguments) $script:capturedArgs = @($Arguments); $script:response }
    $result = Publish-NuGetPackage -PackagePath $validPath -DotNetInvoker $pushInvoker -WarningVariable capturedWarning
    Assert-Equal 'Pushed' $result.Outcome 'push success returns Pushed'
    Assert-Equal 'Blasphemous.CustomSettings' $result.PackageId 'push result names package ID'
    Assert-Equal '2.4.6-rc.1' $result.NormalizedVersion 'push result names version'
    Assert-Equal ([IO.Path]::GetFullPath($validPath)) $result.PackagePath 'push result names full path'
    Assert-Equal 9 @($capturedArgs).Count 'push passes exactly nine arguments'
    Assert-Equal 'nuget' $capturedArgs[0] 'dotnet subcommand nuget'
    Assert-Equal 'push' $capturedArgs[1] 'dotnet subcommand push'
    Assert-Equal ([IO.Path]::GetFullPath($validPath)) $capturedArgs[2] 'push sends the full inspected package path'
    Assert-Equal '--api-key' $capturedArgs[3] 'push uses explicit api-key option'
    Assert-Equal $secret $capturedArgs[4] 'push receives the environment key as one argument'
    Assert-Equal '--source' $capturedArgs[5] 'push uses explicit source option'
    Assert-Equal $feed $capturedArgs[6] 'push uses the fixed official source'
    Assert-Equal '--skip-duplicate --force-english-output' (($capturedArgs[7..8]) -join ' ') 'push requests both checked options'
    Assert-True (@($capturedWarning | Where-Object { $null -ne $_ }).Count -eq 0) 'confirmed push emits no occupied warning'

    'only the expected duplicate line, with or without the NuGet warn prefix, at exit zero becomes a visible, scoped warning-success'
    $duplicateOutput = "Package '$validPath' already exists at feed '$feed'.`r`n"
    $duplicateWarningOutput = "warn : $duplicateOutput"
    foreach ($occupied in @(
        @{ StdOut = $duplicateOutput; StdErr = '' },
        @{ StdOut = ''; StdErr = "Determining projects to restore...`n$duplicateOutput" },
        @{ StdOut = "warning NU...: optional diagnostic`n"; StdErr = $duplicateOutput },
        @{ StdOut = $duplicateWarningOutput; StdErr = '' },
        @{ StdOut = ''; StdErr = "Determining projects to restore...`n$duplicateWarningOutput" },
        @{ StdOut = "warning NU...: optional diagnostic`n"; StdErr = $duplicateWarningOutput }
    )) {
        $response = [pscustomobject]@{ ExitCode = 0; StdOut = $occupied.StdOut; StdErr = $occupied.StdErr }
        $warnings = $null
        $result = Publish-NuGetPackage -PackagePath $validPath -DotNetInvoker $pushInvoker -WarningVariable warnings -WarningAction SilentlyContinue
        Assert-Equal 'AlreadyExists' $result.Outcome 'observed duplicate returns AlreadyExists'
        Assert-Equal 'Blasphemous.CustomSettings' $result.PackageId 'warning-success result names nuspec ID'
        Assert-Equal '2.4.6-rc.1' $result.NormalizedVersion 'warning-success result names normalized filename version'
        $warningText = @($warnings | ForEach-Object { $_.ToString() }) -join "`n"
        Assert-Match $warningText "package 'Blasphemous\.CustomSettings' version '2\.4\.6-rc\.1' already exists" 'warning names exact package ID and version'
        Assert-Match $warningText 'effective upload was skipped' 'warning states the upload was skipped'
        Assert-Match $warningText 'not replaced' 'warning states existing package was not replaced'
        Assert-Match $warningText 'contents were not verified against this build' 'warning states existing contents were not verified'
        Assert-Match $warningText 'does not identify which tag or build originally occupied' 'warning does not attribute an occupation owner'
    }

    'nonzero exits never become occupied successes and all captured detail is sanitized'
    $cases = @(
        @{ Name = 'duplicate-looking line with nonzero exit'; StdOut = $duplicateOutput; StdErr = "fatal: auth for $secret failed"; Pattern = 'failed with exit code 1; this is not treated as an occupied version' },
        @{ Name = 'pushed-looking line with nonzero exit'; StdOut = $pushedLine; StdErr = "server unavailable using $secret"; Pattern = 'failed with exit code 2; this is not treated as an occupied version' },
        @{ Name = 'authentication failure with no recognized lines'; StdOut = ''; StdErr = "401 Unauthorized $secret"; Pattern = 'failed with exit code 1; this is not treated as an occupied version' },
        @{ Name = 'empty stdout with a duplicate line only on stderr and nonzero'; StdOut = ''; StdErr = "$duplicateOutput $secret"; Pattern = 'failed with exit code 1; this is not treated as an occupied version' }
    )
    for ($i = 0; $i -lt $cases.Count; $i++) {
        $case = $cases[$i]
        $response = [pscustomobject]@{ ExitCode = $(if ($i -eq 1) { 2 } else { 1 }); StdOut = $case.StdOut; StdErr = $case.StdErr }
        $warnings = $null
        Assert-SanitizedFailure { Publish-NuGetPackage -PackagePath $validPath -DotNetInvoker $pushInvoker } $case.Pattern $case.Name
        Assert-True (@($warnings | Where-Object { $null -ne $_ }).Count -eq 0) "$($case.Name) emits no occupied warning"
    }

    'exit zero with neither, both, or malformed signals fails as unknown and is sanitized'
    $indeterminate = @(
        @{ Name = 'empty output'; StdOut = ''; StdErr = ''; Pattern = 'matched neither the observed pushed signal nor the observed occupied-version signal' },
        @{ Name = 'unrecognized prose'; StdOut = "Successfully uploaded $secret"; StdErr = ''; Pattern = 'matched neither' },
        @{ Name = 'localized or incomplete duplicate'; StdOut = "已存在 $secret"; StdErr = "Package 'x' already exists at feed 'y'"; Pattern = 'matched neither' },
        @{ Name = 'occupied-looking line with a non-warning prefix'; StdOut = "error : $duplicateOutput"; StdErr = ''; Pattern = 'matched neither' },
        @{ Name = 'embedded pushed line'; StdOut = "prefix $pushedLine"; StdErr = ''; Pattern = 'matched neither' },
        @{ Name = 'duplicate and pushed lines together'; StdOut = "$pushedLine`n$duplicateOutput"; StdErr = ''; Pattern = 'both the observed pushed signal and the observed occupied-version signal' },
        @{ Name = 'signals split across stdout and stderr'; StdOut = $pushedLine; StdErr = $duplicateOutput; Pattern = 'both the observed pushed signal' }
    )
    foreach ($case in $indeterminate) {
        $response = [pscustomobject]@{ ExitCode = 0; StdOut = $case.StdOut; StdErr = $case.StdErr }
        $warnings = $null
        Assert-SanitizedFailure { Publish-NuGetPackage -PackagePath $validPath -DotNetInvoker $pushInvoker } $case.Pattern $case.Name
        Assert-True (@($warnings | Where-Object { $null -ne $_ }).Count -eq 0) "$($case.Name) emits no occupied warning"
    }
    $response = $null
    Assert-SanitizedFailure { Publish-NuGetPackage -PackagePath $validPath -DotNetInvoker $pushInvoker } 'returned no result; the publication outcome is unknown' 'null native response is unknown'

    'the initializer uses the package and key exported by release.yml'
    $text = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'Publish-NuGetPackage.ps1'))
    Assert-Match $text 'if \(\$MyInvocation\.InvocationName -ne ''\.''\)' 'module can be imported for isolated classification checks'
    Assert-Match $text 'Publish-NuGetPackage -PackagePath \$package' 'script entry point invokes the tested function'
    Assert-Match $text '\$env:NUPKG_PATH' 'script entry point consumes the required package env'
    Assert-Match $text 'Write-Warning \$message' 'occupied path uses PowerShell visible warning stream'
    Complete-Suite 'PublishNuGetTests'
} finally {
    [Environment]::SetEnvironmentVariable('NUGET_API_KEY', $savedKey, 'Process')
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}
