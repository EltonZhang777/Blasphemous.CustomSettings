Set-StrictMode -Version Latest

# Observed locally with dotnet SDK 10.0.401 (NuGet client 7.6.0) against an
# isolated HTTP loopback stub, using --skip-duplicate --force-english-output:
#   HTTP 201 -> exit 0, stdout ends with "Your package was pushed."
#   HTTP 409 -> exit 0, stdout says "Package '<path>' already exists at feed '<feed>'."
#   HTTP 401/403/500 -> nonzero exit, even with --skip-duplicate.
# Those observations are not a claim about hosted nuget.org. The helper only
# calls an outcome pushed or occupied when the corresponding observed signal is
# present; any other exit-0 output fails closed as indeterminate.
$script:ReleaseNuGetSource = 'https://api.nuget.org/v3/index.json'
$script:ReleaseNuGetDuplicatePattern = "(?im)^\s*Package\s+'[^'\r\n]+'\s+already exists at feed\s+'[^'\r\n]+'\.\s*$"
$script:ReleaseNuGetPushedPattern = '(?im)^\s*Your package was pushed\.\s*$'

function Get-ReleaseNuGetSource {
    <#
    .SYNOPSIS
    Returns the single fixed HTTPS package source used for optional publication.
    .DESCRIPTION
    The source is deliberately not configurable by callers or environment.
    A short-lived OIDC key inherited by dotnet must only be sent to nuget.org.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()
    return $script:ReleaseNuGetSource
}

function Resolve-ReleaseNuGetConfiguration {
    <#
    .SYNOPSIS
    Gates optional NuGet trusted publishing on a configured repository username.

    .DESCRIPTION
    NUGET_USERNAME is supplied by the workflow from repository configuration.
    An absent, empty, or whitespace-only value produces one visible warning and
    a disabled result; it performs no authentication and never invokes push.
    The username is not copied into the returned object or any message. Only a
    boolean is returned so the workflow can conditionally run download, local
    package validation, official OIDC login, and push. Authentication material
    is never an input here.

    Stable and prerelease tags use this same gate and publication path. The
    GitHub draft remains manual: a pushed prerelease package can become public
    and persistent on nuget.org while the GitHub Release is still a draft.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$UserName
    )
    $enabled = -not [string]::IsNullOrWhiteSpace($UserName)
    if (-not $enabled) {
        Write-Warning 'NUGET_USERNAME is not configured; skipping the optional NuGet trusted-publishing integration. No OIDC authentication or package push was attempted. The GitHub draft was already prepared; no NuGet package was published or attached to the GitHub Release.'
    }
    [pscustomobject]@{ Enabled = $enabled }
}

function Protect-ReleaseNuGetText {
    <#
    .SYNOPSIS
    Removes the current short-lived key from diagnostic text before it is shown.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )
    if ($null -eq $Text) { return '' }
    $secret = $env:NUGET_API_KEY
    if (-not [string]::IsNullOrEmpty($secret)) {
        return $Text.Replace($secret, '[REDACTED]')
    }
    return $Text
}

function Test-ReleaseNuGetPackage {
    <#
    .SYNOPSIS
    Revalidates the downloaded nupkg before OIDC login or publication.

    .DESCRIPTION
    The publisher job receives only an artifact produced by the successful
    draft job. This check binds that file back to the tag-derived release
    version and the digest exported after draft artifact verification. It also
    independently checks the established package contract: identity, raw
    nuspec version, title, authors, dependency metadata, packed plugin,
    generated CustomSettings.xml, and the absence of tests or other extras.
    The ZIP/XML readers here never execute package code or touch the network.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$PackageDirectory,

        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExpectedSha256
    )
    $fullDirectory = [IO.Path]::GetFullPath($PackageDirectory)
    if (-not [IO.Directory]::Exists($fullDirectory)) {
        throw "NuGet package artifact directory was not found: $fullDirectory"
    }
    $items = @(Get-ChildItem -LiteralPath $fullDirectory -Force)
    if ($items.Count -ne 1 -or $items[0].PSIsContainer -or $items[0].Extension -ine '.nupkg') {
        $found = if ($items.Count -eq 0) { '<none>' } else { $items.Name -join ', ' }
        throw "Expected exactly one downloaded NuGet package file and no extras. Found: $found"
    }
    $package = $items[0]
    $expectedFileName = Get-ExpectedPackageFileName -Version $Version
    if ($package.Name -cne $expectedFileName) {
        throw "Unexpected NuGet package artifact filename '$($package.Name)'; expected '$expectedFileName' for tag-derived release version '$Version'."
    }
    $normalizedExpected = if ($null -eq $ExpectedSha256) { '' } else { $ExpectedSha256.Trim().ToLowerInvariant() }
    if ($normalizedExpected -cnotmatch '\A[0-9a-f]{64}\z') {
        throw 'Expected package SHA-256 must be a 64-character hexadecimal digest.'
    }
    $actualSha256 = Get-ReleaseFileSha256 -LiteralPath $package.FullName
    if ($actualSha256 -cne $normalizedExpected) {
        throw "Downloaded NuGet package SHA-256 '$actualSha256' does not match the verified build output '$normalizedExpected'; refusing to publish it."
    }
    $contract = Read-ReleasePackageContract -PackagePath $package.FullName -Version $Version
    $normalization = Get-ObservedReleaseNormalization -Version $Version
    [pscustomobject]@{
        PackageDirectory = $fullDirectory
        PackagePath = $contract.PackagePath
        PackageSha256 = $actualSha256
        ExpectedSha256 = $normalizedExpected
        PackageId = $contract.PackageId
        PackageTitle = $contract.PackageTitle
        PackageAuthors = $contract.PackageAuthors
        NuspecVersion = $contract.NuspecVersion
        NormalizedVersion = $normalization.PackageFileVersion
        PackageEntries = $contract.PackageEntries
        PackageDependencies = $contract.PackageDependencies
        DependencyTargetFramework = $contract.DependencyTargetFramework
        PackageDocumentationSha256 = $contract.PackageDocumentationSha256
    }
}

function Publish-ReleaseNuGetPackage {
    <#
    .SYNOPSIS
    Pushes the already verified package with a short-lived key or classifies
    an occupied normalized version from observed dotnet signals.

    .DESCRIPTION
    NUGET_API_KEY must be supplied by the workflow from the official OIDC login
    step output for this step only. It is read from the inherited environment
    by dotnet; this function never adds it to argv, output, results, or thrown
    diagnostics. Captured tool output is redacted before any diagnostic shows
    it. The fixed source and --force-english-output make the occupied signal
    stable across same-tag reruns, alias tags, and normalization collisions.

    With --skip-duplicate, the observed occupied outcome is exit 0 plus the
    "already exists at feed" line and no pushed line. It produces one visible
    warning naming only package ID and normalized target version. It states
    that the existing package was not replaced and its contents were not
    verified against this build, and it does not guess which tag originally
    occupied that version. It is the only successful non-push outcome.

    Authentication, network, server, and other nonzero exits throw. Exit zero
    without exactly one recognized signal also throws instead of claiming a
    push or an occupied version. Tests inject a fake DotNetInvoker; production
    uses Invoke-NativeProcess and never invokes real dotnet from these tests.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$PackageDirectory,

        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExpectedSha256,

        [scriptblock]$DotNetInvoker
    )
    if ([string]::IsNullOrWhiteSpace($env:NUGET_API_KEY)) {
        throw 'NUGET_API_KEY is empty; NuGet publication requires the short-lived API key from the OIDC login step.'
    }
    $package = Test-ReleaseNuGetPackage -PackageDirectory $PackageDirectory -Version $Version -ExpectedSha256 $ExpectedSha256
    if (-not $PSBoundParameters.ContainsKey('DotNetInvoker')) {
        $DotNetInvoker = {
            param([string[]]$Arguments)
            Invoke-NativeProcess -FilePath 'dotnet' -Arguments $Arguments
        }
    }
    $source = Get-ReleaseNuGetSource
    $arguments = @(
        'nuget', 'push', $package.PackagePath,
        '--source', $source,
        '--skip-duplicate',
        '--force-english-output'
    )
    $response = & $DotNetInvoker $arguments
    if ($null -eq $response) {
        throw 'dotnet nuget push returned no result; the publication outcome is unknown. Inspect the feed before retrying.'
    }
    $exitCodeProperty = $response.PSObject.Properties['ExitCode']
    if ($null -eq $exitCodeProperty -or $null -eq $exitCodeProperty.Value) {
        throw 'dotnet nuget push returned no usable exit code; the publication outcome is unknown. Inspect the feed before retrying.'
    }
    $exitCode = [int]$exitCodeProperty.Value
    $stdoutProperty = $response.PSObject.Properties['StdOut']
    $stdout = if ($null -ne $stdoutProperty -and $null -ne $stdoutProperty.Value) { [string]$stdoutProperty.Value } else { '' }
    $stderrProperty = $response.PSObject.Properties['StdErr']
    $stderr = if ($null -ne $stderrProperty -and $null -ne $stderrProperty.Value) { [string]$stderrProperty.Value } else { '' }
    $combinedOutput = "$stdout`n$stderr"

    if ($exitCode -ne 0) {
        $detail = ((($stderr.Trim() + "`n" + $stdout.Trim()).Trim()))
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = '<no captured output>' }
        $detail = Protect-ReleaseNuGetText -Text $detail
        throw "dotnet nuget push failed with exit code $exitCode; this is not treated as an occupied version and the release run must fail. dotnet output: $detail"
    }

    $hasDuplicateSignal = [regex]::IsMatch($combinedOutput, $script:ReleaseNuGetDuplicatePattern)
    $hasPushedSignal = [regex]::IsMatch($combinedOutput, $script:ReleaseNuGetPushedPattern)
    if ($hasDuplicateSignal -and $hasPushedSignal) {
        throw 'dotnet nuget push exited 0 with both the observed pushed signal and the observed occupied-version signal; the publication outcome is ambiguous and is not treated as an occupied version or a successful push.'
    }
    if (-not $hasDuplicateSignal -and -not $hasPushedSignal) {
        $detail = Protect-ReleaseNuGetText -Text $(if ([string]::IsNullOrWhiteSpace($combinedOutput.Trim())) { '<no captured output>' } else { $combinedOutput.Trim() })
        throw "dotnet nuget push exited 0 but its output matched neither the observed pushed signal nor the observed occupied-version signal; the publication outcome is unknown. dotnet output: $detail"
    }

    if ($hasDuplicateSignal) {
        $message = "NuGet package '$($package.PackageId)' version '$($package.NormalizedVersion)' already exists at nuget.org; the effective upload was skipped. The existing package was not replaced and its contents were not verified against this build. This does not identify which tag or build originally occupied the version."
        Write-Warning $message
        return [pscustomobject]@{
            Outcome = 'AlreadyExists'
            PackageId = $package.PackageId
            NormalizedVersion = $package.NormalizedVersion
            ReleaseVersion = $package.NuspecVersion
            PackagePath = $package.PackagePath
            PackageSha256 = $package.PackageSha256
            Source = $source
            ExitCode = 0
        }
    }

    [pscustomobject]@{
        Outcome = 'Pushed'
        PackageId = $package.PackageId
        NormalizedVersion = $package.NormalizedVersion
        ReleaseVersion = $package.NuspecVersion
        PackagePath = $package.PackagePath
        PackageSha256 = $package.PackageSha256
        Source = $source
        ExitCode = 0
    }
}
