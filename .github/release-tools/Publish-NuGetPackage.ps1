#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Invoke-NativeProcess.ps1')

$script:NuGetSource = 'https://api.nuget.org/v3/index.json'
# Output shapes this helper accepts with --skip-duplicate --force-english-output:
# a successful push reports "Your package was pushed."; an occupied version
# reports "warn : Package '<path>' already exists at feed '<feed>'." with exit 0.
# Live pushed and occupied-version responses are NOT RUN in local acceptance;
# the classification below is exercised only with injected fixture results.
$script:DuplicatePattern = "(?im)^\s*(?:warn\s*:\s*)?Package\s+'[^'\r\n]+'\s+already exists at feed\s+'[^'\r\n]+'\.\s*$"
$script:PushedPattern = '(?im)^\s*Your package was pushed\.\s*$'

function Protect-NuGetText {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $secret = $env:NUGET_API_KEY
    if (-not [string]::IsNullOrEmpty($secret)) {
        return $Text.Replace($secret, '[REDACTED]')
    }
    return $Text
}

function Read-NuGetIdentity {
    param([Parameter(Mandatory)][string]$PackagePath)
    $fullPath = [IO.Path]::GetFullPath($PackagePath)
    if (-not [IO.File]::Exists($fullPath)) {
        throw "NuGet package was not found: $fullPath"
    }
    $fileName = [IO.Path]::GetFileName($fullPath)
    $archive = [IO.Compression.ZipFile]::OpenRead($fullPath)
    try {
        $nuspecs = @($archive.Entries | Where-Object { $_.FullName -notmatch '[/\\]' -and $_.FullName.EndsWith('.nuspec', [StringComparison]::OrdinalIgnoreCase) })
        if ($nuspecs.Count -ne 1) {
            throw "Expected exactly one root nuspec in '$fileName'; found $($nuspecs.Count)."
        }
        $reader = [IO.StreamReader]::new($nuspecs[0].Open(), [Text.UTF8Encoding]::new($false), $true)
        try {
            [xml]$nuspec = $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
        }
    } finally {
        $archive.Dispose()
    }
    $id = [string]$nuspec.package.metadata.id
    if ($id -cnotmatch '\A[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?\z') {
        throw "The nuspec package id '$id' is not a valid package identity."
    }
    $prefix = "$id."
    if (-not $fileName.StartsWith($prefix, [StringComparison]::Ordinal) -or -not $fileName.EndsWith('.nupkg', [StringComparison]::Ordinal)) {
        throw "Package filename '$fileName' does not start with '$prefix' and end in .nupkg; cannot identify its normalized target version."
    }
    $normalizedVersion = $fileName.Substring($prefix.Length, $fileName.Length - $prefix.Length - '.nupkg'.Length)
    if ($normalizedVersion -cnotmatch '\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?\z') {
        throw "Package filename '$fileName' does not carry a normalized SemVer target version."
    }
    [pscustomobject]@{ PackageId = $id; NormalizedVersion = $normalizedVersion; PackagePath = $fullPath; FileName = $fileName }
}

function Publish-NuGetPackage {
    <#
    .SYNOPSIS
    Pushes the already packed nupkg to the fixed nuget.org source and turns
    only observed occupied-version output into a visible warning-success.

    .DESCRIPTION
    A nonzero exit always fails. An exit zero with both observed signals, or
    neither, fails as indeterminate. Only exit zero with the observed duplicate
    signal alone succeeds with a warning that names the package ID and
    normalized target version from the actual package filename. The warning
    makes no claim about which tag or build originally occupied the version.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$PackagePath,
        [scriptblock]$DotNetInvoker
    )
    if ([string]::IsNullOrWhiteSpace($env:NUGET_API_KEY)) {
        throw 'NUGET_API_KEY is empty; NuGet publication requires the short-lived API key from the OIDC login step.'
    }
    $identity = Read-NuGetIdentity -PackagePath $PackagePath
    if (-not $PSBoundParameters.ContainsKey('DotNetInvoker')) {
        $DotNetInvoker = {
            param([string[]]$Arguments)
            Invoke-NativeProcess -FilePath 'dotnet' -Arguments $Arguments
        }
    }
    $arguments = @(
        'nuget', 'push', $identity.PackagePath,
        '--api-key', $env:NUGET_API_KEY,
        '--source', $script:NuGetSource,
        '--skip-duplicate',
        '--force-english-output'
    )
    $response = & $DotNetInvoker $arguments
    if ($null -eq $response) {
        throw 'dotnet nuget push returned no result; the publication outcome is unknown.'
    }
    $exitCode = [int]$response.ExitCode
    $stdout = [string]$response.StdOut
    $stderr = [string]$response.StdErr
    $combinedOutput = "$stdout`n$stderr"
    if ($exitCode -ne 0) {
        $detail = Protect-NuGetText -Text (($stderr.Trim() + "`n" + $stdout.Trim()).Trim())
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = '<no captured output>' }
        throw "dotnet nuget push failed with exit code $exitCode; this is not treated as an occupied version and the release run fails. dotnet output: $detail"
    }

    $occupiedSignal = [regex]::IsMatch($combinedOutput, $script:DuplicatePattern)
    $pushedSignal = [regex]::IsMatch($combinedOutput, $script:PushedPattern)
    if ($occupiedSignal -and $pushedSignal) {
        throw 'dotnet nuget push exited 0 with both the observed pushed signal and the observed occupied-version signal; the outcome is ambiguous and is not treated as occupied or as a successful push.'
    }
    if (-not $occupiedSignal -and -not $pushedSignal) {
        $detail = Protect-NuGetText -Text $(if ([string]::IsNullOrWhiteSpace($combinedOutput.Trim())) { '<no captured output>' } else { $combinedOutput.Trim() })
        throw "dotnet nuget push exited 0 but its output matched neither the observed pushed signal nor the observed occupied-version signal; the outcome is unknown. dotnet output: $detail"
    }
    if ($occupiedSignal) {
        $message = "NuGet package '$($identity.PackageId)' version '$($identity.NormalizedVersion)' already exists at nuget.org; the effective upload was skipped. The existing package was not replaced and its contents were not verified against this build. This warning does not identify which tag or build originally occupied the version."
        Write-Warning $message
        return [pscustomobject]@{
            Outcome = 'AlreadyExists'
            PackageId = $identity.PackageId
            NormalizedVersion = $identity.NormalizedVersion
            PackagePath = $identity.PackagePath
        }
    }
    [pscustomobject]@{
        Outcome = 'Pushed'
        PackageId = $identity.PackageId
        NormalizedVersion = $identity.NormalizedVersion
        PackagePath = $identity.PackagePath
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $package = $env:NUPKG_PATH
    if ([string]::IsNullOrWhiteSpace($package)) { throw 'NUPKG_PATH is required.' }
    $result = Publish-NuGetPackage -PackagePath $package
    Write-Host "NuGet publication outcome for '$($result.PackageId)' normalized version '$($result.NormalizedVersion)': $($result.Outcome)."
}
