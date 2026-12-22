#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$releaseDirectory = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

foreach ($helper in @(
    'Invoke-NativeProcess.ps1',
    'ReleaseVersion.ps1',
    'ReleaseAncestry.ps1',
    'ReleaseArtifacts.ps1',
    'Sync-DraftRelease.ps1'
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

$projectFile = Join-Path $repositoryRoot 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'
$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-release-helper-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)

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

function New-SyntheticArtifactFixture {
    param(
        [Parameter(Mandatory)][string]$Parent,
        [string]$Version = '1.2.3+build.1848',
        [string]$Id = 'Blasphemous.CustomSettings',
        [string]$PackageVersion = '1.2.3'
    )
    $root = Join-Path $Parent ('fixture-' + [guid]::NewGuid().ToString('N'))
    $pluginPath = Join-Path $root 'Blasphemous.CustomSettings/bin/Release/CustomSettings.dll'
    $dataPath = Join-Path $root 'restored/Blasphemous.NewbieEltonLibs.dll'
    $zipPath = Join-Path $root 'publish/CustomSettings.zip'
    $packageDirectory = Join-Path $root 'artifacts/release/package'
    foreach ($directory in @((Split-Path -Parent $pluginPath), (Split-Path -Parent $dataPath), (Split-Path -Parent $zipPath), $packageDirectory)) {
        [void][IO.Directory]::CreateDirectory($directory)
    }
    $pluginBytes = [Text.Encoding]::UTF8.GetBytes('synthetic fresh plugin bytes')
    $dataBytes = [Text.Encoding]::UTF8.GetBytes('synthetic declared data bytes')
    $documentationBytes = [Text.Encoding]::UTF8.GetBytes(@"
<?xml version="1.0"?>
<doc>
    <assembly>
        <name>CustomSettings</name>
    </assembly>
    <members>
        <member name="T:Synthetic.GeneratedDocumentationFixture">
            <summary>Synthetic generated XML documentation for package contract tests.</summary>
        </member>
    </members>
</doc>
"@)
    [IO.File]::WriteAllBytes($pluginPath, $pluginBytes)
    [IO.File]::WriteAllBytes($dataPath, $dataBytes)
    $documentationPath = Join-Path (Split-Path -Parent $pluginPath) 'CustomSettings.xml'
    [IO.File]::WriteAllBytes($documentationPath, $documentationBytes)
    $runtime = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        Write-ZipEntry $runtime 'data/Blasphemous.NewbieEltonLibs.dll' $dataBytes
        Write-ZipEntry $runtime 'plugins/CustomSettings.dll' $pluginBytes
    } finally {
        $runtime.Dispose()
    }
    $packagePath = Join-Path $packageDirectory "$Id.$PackageVersion.nupkg"
    $nuspec = @"
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2010/07/nuspec.xsd">
  <metadata>
    <id>$Id</id>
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
        Write-ZipEntry $package "$Id.nuspec" ([Text.Encoding]::UTF8.GetBytes($nuspec))
        Write-ZipEntry $package 'lib/net35/CustomSettings.dll' $pluginBytes
        Write-ZipEntry $package 'lib/net35/CustomSettings.xml' $documentationBytes
        Write-ZipEntry $package '_rels/.rels' ([Text.Encoding]::UTF8.GetBytes('<Relationships />'))
        Write-ZipEntry $package '[Content_Types].xml' ([Text.Encoding]::UTF8.GetBytes('<Types />'))
        Write-ZipEntry $package 'package/services/metadata/core-properties/nuget.psmdcp' ([Text.Encoding]::UTF8.GetBytes('<coreProperties />'))
    } finally {
        $package.Dispose()
    }
    [pscustomobject]@{
        Root = $root
        PluginPath = $pluginPath
        DocumentationPath = $documentationPath
        DataPath = $dataPath
        ZipPath = $zipPath
        PackageDirectory = $packageDirectory
        PackagePath = $packagePath
    }
}

function Copy-ArtifactFixture {
    param([Parameter(Mandatory)]$Fixture, [Parameter(Mandatory)][string]$Parent)
    $copy = Join-Path $Parent ('copy-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($copy)
    Copy-Item -Path (Join-Path $Fixture.Root '*') -Destination $copy -Recurse
    [pscustomobject]@{
        Root = $copy
        PluginPath = Join-Path $copy 'Blasphemous.CustomSettings/bin/Release/CustomSettings.dll'
        DocumentationPath = Join-Path $copy 'Blasphemous.CustomSettings/bin/Release/CustomSettings.xml'
        DataPath = Join-Path $copy 'restored/Blasphemous.NewbieEltonLibs.dll'
        ZipPath = Join-Path $copy 'publish/CustomSettings.zip'
        PackageDirectory = Join-Path $copy 'artifacts/release/package'
        PackagePath = Join-Path $copy 'artifacts/release/package/Blasphemous.CustomSettings.1.2.3.nupkg'
    }
}

function New-GhHttpResponse {
    param(
        [int]$Status,
        [string]$Reason = 'OK',
        $Body = $null,
        [int]$ExitCode = 0,
        [string]$StandardError = ''
    )
    $json = ''
    if ($null -ne $Body) { $json = $Body | ConvertTo-Json -Depth 12 -Compress }
    [pscustomobject]@{
        ExitCode = $ExitCode
        StdOut = "HTTP/2.0 $Status $Reason`r`ncontent-type: application/json; charset=utf-8`r`nx-ratelimit-remaining: 4999`r`n`r`n$json"
        StdErr = $StandardError
    }
}

function New-GhGraphqlResponse {
    param(
        $Body = $null,
        [int]$ExitCode = 0,
        [string]$StandardError = ''
    )
    $json = ''
    if ($Body -is [string]) {
        $json = $Body
    } elseif ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 12 -Compress
    }
    [pscustomobject]@{
        ExitCode = $ExitCode
        StdOut = $json
        StdErr = $StandardError
    }
}

function New-GhDraftReference {
    param(
        [long]$DatabaseId = 42,
        [bool]$IsDraft = $true
    )
    New-GhGraphqlResponse -Body ([pscustomobject]@{
        data = [pscustomobject]@{
            repository = [pscustomobject]@{
                release = [pscustomobject]@{
                    databaseId = $DatabaseId
                    isDraft = $IsDraft
                }
            }
        }
    })
}

function New-GhNoReleaseReference {
    New-GhGraphqlResponse -Body ([pscustomobject]@{
        data = [pscustomobject]@{
            repository = [pscustomobject]@{
                release = $null
            }
        }
    })
}

function New-FakeGh {
    param([object[]]$Responses)
    $state = [pscustomobject]@{
        Responses = @($Responses)
        Index = 0
        Calls = [Collections.Generic.List[object]]::new()
    }
    $invoker = {
        param([string[]]$Arguments)
        $state.Calls.Add([string[]]$Arguments.Clone())
        if ($state.Index -ge $state.Responses.Count) {
            throw "Fake gh received an unexpected call: $($Arguments -join ' ')"
        }
        $response = $state.Responses[$state.Index]
        $state.Index++
        return $response
    }.GetNewClosure()
    [pscustomobject]@{ Invoker = $invoker; State = $state }
}

function New-GhAsset {
    param([int]$Id, [string]$Name)
    [pscustomobject]@{ id = $Id; name = $Name; size = 12; content_type = 'application/zip' }
}

function New-GhRelease {
    param(
        [string]$Tag,
        [bool]$Draft,
        [bool]$Prerelease = $false,
        [string]$Name = 'Existing title',
        [string]$Body = 'Existing notes',
        [object[]]$Assets = @()
    )
    [pscustomobject]@{
        id = 42
        tag_name = $Tag
        name = $Name
        body = $Body
        draft = $Draft
        prerelease = $Prerelease
        assets = @($Assets)
    }
}

try {
    Write-Host '[ReleaseVersion] accepted grammar'
    $validTags = @(
        '0.0.4', '1.2.3', '10.20.30', '1.1.2-prerelease+meta', '1.1.2+meta',
        '1.1.2+meta-valid', '1.0.0-alpha', '1.0.0-beta', '1.0.0-alpha.beta',
        '1.0.0-alpha.beta.1', '1.0.0-alpha.1', '1.0.0-alpha0.valid', '1.0.0-alpha.0valid',
        '1.0.0-alpha-a.b-c-somethinglong+build.1-aef.1-its-okay', '1.0.0-rc.1+build.1',
        '2.0.0-rc.1+build.123', '1.2.3-beta', '10.2.3-DEV-SNAPSHOT', '1.2.3-SNAPSHOT-123',
        '2.0.0+build.1848', '2.0.1-alpha.1227', '1.0.0-alpha+beta',
        '1.2.3----RC-SNAPSHOT.12.9.1--.12+788', '1.0.0+0.build.1-rc.10000aaa-kk-0.1',
        '99999999999999999999999.999999999999999999.99999999999999999',
        '1.0.0-0A.is.legal', '1.0.0-01a', '1.0.0+001', '1.0.0+20130313144700', '1.0.0-rc.0',
        'v0.0.4', 'v1.2.3-rc.1', 'v2.0.0-rc.1+exp.sha.5114f85', 'v1.0.0+001'
    )
    foreach ($tag in $validTags) {
        $parsed = ConvertTo-ReleaseVersion -Tag $tag
        $expectedVersion = if ($tag.StartsWith('v', [StringComparison]::Ordinal)) { $tag.Substring(1) } else { $tag }
        Assert-Equal $tag $parsed.Tag "tag is retained literally for $tag"
        Assert-Equal $expectedVersion $parsed.Version "version removes at most one lowercase v for $tag"
    }

    Write-Host '[ReleaseVersion] rejected grammar and unsafe input'
    $invalidTags = @(
        '', 'V1.2.3', 'vv1.2.3', 'vV1.2.3', 'v', '1', '1.2', '1.2.3.4',
        '01.2.3', '1.02.3', '1.2.03', '1.2.3-0123', '1.2.3-0123.0123', '1.0.0-alpha.01',
        '1.2.3-', '1.2.3+', '1.2.3-alpha..1', '1.2.3-alpha.', '1.2.3-.alpha',
        '1.2.3+build..5', '1.2.3+build.', '1.2.3+.build', '1.2.3-+meta', '1.2.3-alpha+',
        '1.2.3-alpha_beta', '1.2.3+build_meta', '1.2.3+meta+more', '1.2.3-alpha.01+meta',
        '1.2.3 ', ' 1.2.3', "1.2.3`n", "1.2.3`r", "1.2.3`t", "1.2.3`0",
        '1.2.3.DEV', 'alpha', 'alpha.beta', '+invalid', '-invalid', '1.2-SNAPSHOT',
        '1.0.0-ä', '１.2.3', '1.2.٣', '1.2.3;echo', '1.2.3$(id)', '1.2.3`id',
        '1.2.3+meta; echo', '1.2.3-alpha/evil', 'refs/tags/v1.2.3', 'v1.2.3+build%20', $null
    )
    foreach ($tag in $invalidTags) {
        $null = Assert-Throws { ConvertTo-ReleaseVersion -Tag $tag } 'Invalid release tag' "reject malformed or unsafe tag"
    }

    Write-Host '[ReleaseVersion] project title and release metadata'
    $beforeMetadata = Get-Item -LiteralPath $projectFile
    $projectHashBefore = (Get-FileHash -LiteralPath $projectFile -Algorithm SHA256).Hash
    $metadataCases = @(
        @{ Tag = 'v1.2.3'; Version = '1.2.3'; Title = 'Custom Settings 1.2.3' },
        @{ Tag = '1.2.3-rc.1'; Version = '1.2.3-rc.1'; Title = 'Custom Settings 1.2.3-rc.1' },
        @{ Tag = '1.2.3+build.1848'; Version = '1.2.3+build.1848'; Title = 'Custom Settings 1.2.3+build.1848' },
        @{ Tag = 'v2.0.0-rc.1+exp.sha.5114f85'; Version = '2.0.0-rc.1+exp.sha.5114f85'; Title = 'Custom Settings 2.0.0-rc.1+exp.sha.5114f85' }
    )
    foreach ($case in $metadataCases) {
        $metadata = Resolve-ReleaseMetadata -Tag $case.Tag -ProjectFile $projectFile
        Assert-Equal $case.Tag $metadata.Tag 'metadata retains the literal tag'
        Assert-Equal 'Custom Settings' $metadata.ProjectTitle 'title is read from the project'
        Assert-Equal $case.Version $metadata.Version 'build override is tag-derived without a leading v'
        Assert-Equal $case.Title $metadata.ReleaseTitle 'release title uses <Title> <Version>'
    }
    $projectSource = Get-Content -LiteralPath $projectFile -Raw
    Assert-True ($projectSource -match '<Version>0\.1\.0</Version>') 'checked-in project version stays 0.1.0'
    Assert-Equal $beforeMetadata.LastWriteTimeUtc $((Get-Item -LiteralPath $projectFile).LastWriteTimeUtc) 'metadata resolution leaves the project timestamp unchanged'
    Assert-Equal $projectHashBefore ((Get-FileHash -LiteralPath $projectFile -Algorithm SHA256).Hash) 'metadata resolution leaves the project bytes unchanged'
    $titleless = Join-Path $testTemp 'titleless.csproj'
    [IO.File]::WriteAllText($titleless, '<Project><PropertyGroup><Title>  </Title></PropertyGroup></Project>')
    Assert-Throws { Resolve-ReleaseMetadata -Tag '1.2.3' -ProjectFile $titleless } 'Title' 'a missing or blank project title fails'

    Write-Host '[ReleaseArtifacts] NuGet filename normalization and provenance checks'
    Assert-Equal 'Blasphemous.CustomSettings.1.2.3.nupkg' (Get-ExpectedPackageFileName -Version '1.2.3') 'stable package filename'
    Assert-Equal 'Blasphemous.CustomSettings.1.2.3-rc.1.nupkg' (Get-ExpectedPackageFileName -Version '1.2.3-rc.1') 'prerelease package filename'
    Assert-Equal 'Blasphemous.CustomSettings.1.2.3.nupkg' (Get-ExpectedPackageFileName -Version '1.2.3+build.1848') 'NuGet filename omits build metadata as observed with SDK 10.0.401'
    Assert-Equal 'Blasphemous.CustomSettings.2.0.0-rc.1.nupkg' (Get-ExpectedPackageFileName -Version '2.0.0-rc.1+exp.sha.5114f85') 'combined version filename omits only build metadata'

    Write-Host '[ReleaseVersion] explicit tool normalization object observed with SDK 10.0.401'
    $normalizationCases = @(
        @{ Version = '1.2.3'; AssemblyVersion = '1.2.3.0'; FileVersion = '1.2.3.0'; InformationalVersion = '1.2.3'; ProductVersion = '1.2.3'; ModInfoVersion = '1.2.3'; NuspecVersion = '1.2.3'; PackageFileVersion = '1.2.3' },
        @{ Version = '1.2.3-rc.1'; AssemblyVersion = '1.2.3.0'; FileVersion = '1.2.3.0'; InformationalVersion = '1.2.3-rc.1'; ProductVersion = '1.2.3-rc.1'; ModInfoVersion = '1.2.3-rc.1'; NuspecVersion = '1.2.3-rc.1'; PackageFileVersion = '1.2.3-rc.1' },
        @{ Version = '1.2.3+build.1848'; AssemblyVersion = '1.2.3.0'; FileVersion = '1.2.3.0'; InformationalVersion = '1.2.3+build.1848'; ProductVersion = '1.2.3+build.1848'; ModInfoVersion = '1.2.3+build.1848'; NuspecVersion = '1.2.3+build.1848'; PackageFileVersion = '1.2.3' },
        @{ Version = '2.0.0-rc.1+exp.sha.5114f85'; AssemblyVersion = '2.0.0.0'; FileVersion = '2.0.0.0'; InformationalVersion = '2.0.0-rc.1+exp.sha.5114f85'; ProductVersion = '2.0.0-rc.1+exp.sha.5114f85'; ModInfoVersion = '2.0.0-rc.1+exp.sha.5114f85'; NuspecVersion = '2.0.0-rc.1+exp.sha.5114f85'; PackageFileVersion = '2.0.0-rc.1' }
    )
    foreach ($case in $normalizationCases) {
        $normalized = Get-ObservedReleaseNormalization -Version $case.Version
        Assert-Equal $case.Version $normalized.Version 'normalization retains the raw tag-derived version'
        Assert-Equal $case.AssemblyVersion $normalized.AssemblyVersion 'assembly identity uses the observed numeric four-part mapping'
        Assert-Equal $case.FileVersion $normalized.FileVersion 'file version uses the observed numeric four-part mapping'
        Assert-Equal $case.InformationalVersion $normalized.InformationalVersion 'informational version retains the raw tag-derived version'
        Assert-Equal $case.ProductVersion $normalized.ProductVersion 'product version retains the raw tag-derived version'
        Assert-Equal $case.ModInfoVersion $normalized.ModInfoVersion 'generated ModInfo uses the raw tag-derived version'
        Assert-Equal $case.NuspecVersion $normalized.NuspecVersion 'nuspec uses the raw tag-derived version'
        Assert-Equal $case.PackageFileVersion $normalized.PackageFileVersion 'only the package filename form omits build metadata'
    }
    Assert-Throws { Get-ObservedReleaseNormalization -Version 'v1.2.3' } 'without a leading v' 'normalization takes the tag-derived version, not the literal tag'
    Assert-Throws { Get-ObservedReleaseNormalization -Version '1.2.3 ' } 'Invalid release tag' 'normalization never accepts malformed versions'

    Write-Host '[ReleaseArtifacts] generated ModInfo and compiled assembly metadata readers'
    $attributeBlob = [byte[]]@(1, 0, 3, 0x41, 0x2B, 0x42, 0, 0)
    Assert-Equal 'A+B' (ConvertFrom-ReleaseAssemblyAttributeString -Blob $attributeBlob) 'decodes a fixed assembly attribute string blob'
    $longAttributeBlob = [byte[]]::new(134)
    $longAttributeBlob[0] = 1
    $longAttributeBlob[2] = 0x80
    $longAttributeBlob[3] = 0x80
    for ($index = 4; $index -lt 132; $index++) { $longAttributeBlob[$index] = 0x61 }
    Assert-Equal ('a' * 128) (ConvertFrom-ReleaseAssemblyAttributeString -Blob $longAttributeBlob) 'decodes a two-byte compressed attribute string length'
    $veryLongAttributeBlob = [byte[]]::new(16392)
    $veryLongAttributeBlob[0] = 1
    $veryLongAttributeBlob[2] = 0xC0
    $veryLongAttributeBlob[4] = 0x40
    for ($index = 6; $index -lt 16390; $index++) { $veryLongAttributeBlob[$index] = 0x62 }
    Assert-Equal ('b' * 16384) (ConvertFrom-ReleaseAssemblyAttributeString -Blob $veryLongAttributeBlob) 'decodes a four-byte compressed attribute string length'
    Assert-Throws { ConvertFrom-ReleaseAssemblyAttributeString -Blob ([byte[]]@(2, 0, 3, 0x41, 0x2B, 0x42, 0, 0)) } 'prolog' 'rejects a malformed attribute prolog'
    Assert-Throws { ConvertFrom-ReleaseAssemblyAttributeString -Blob ([byte[]]@(1, 0, 3, 0x41, 0x2B, 0x42, 0, 1)) } 'trailing' 'rejects unexpected trailing attribute data'
    Assert-Throws { ConvertFrom-ReleaseAssemblyAttributeString -Blob ([byte[]]@(1, 0, 0xE0, 0, 0, 0, 0, 0, 0)) } 'length prefix' 'rejects an invalid compressed string length prefix'
    Assert-Throws { ConvertFrom-ReleaseAssemblyAttributeString -Blob ([byte[]]@(1, 0, 4, 0x41, 0x2B, 0x42, 0, 0)) } 'length' 'rejects a truncated attribute string'
    $modInfoFixture = Join-Path $testTemp 'ModInfo.cs'
    $modInfoText = 'namespace Blasphemous.CustomSettings { internal static class ModInfo { public const string MOD_ID = "Blasphemous.CustomSettings"; public const string MOD_NAME = "Custom Settings"; public const string MOD_AUTHOR = "NewbieElton"; public const string MOD_VERSION = "2.0.0-rc.1+exp.sha.5114f85"; } }'
    [IO.File]::WriteAllText($modInfoFixture, $modInfoText)
    $modInfo = Read-ReleaseGeneratedModInfo -LiteralPath $modInfoFixture
    Assert-Equal 'Blasphemous.CustomSettings' $modInfo.Id 'reads generated MOD_ID'
    Assert-Equal 'Custom Settings' $modInfo.Name 'reads generated MOD_NAME'
    Assert-Equal 'NewbieElton' $modInfo.Author 'reads generated MOD_AUTHOR'
    Assert-Equal '2.0.0-rc.1+exp.sha.5114f85' $modInfo.Version 'reads generated MOD_VERSION verbatim'
    $duplicateModInfo = Join-Path $testTemp 'DuplicateModInfo.cs'
    [IO.File]::WriteAllText($duplicateModInfo, $modInfoText + ' public const string MOD_VERSION = "9.9.9";')
    Assert-Throws { Read-ReleaseGeneratedModInfo -LiteralPath $duplicateModInfo } 'MOD_VERSION' 'duplicate generated version constants are refused'
    $missingModInfo = Join-Path $testTemp 'MissingModInfo.cs'
    [IO.File]::WriteAllText($missingModInfo, 'namespace Blasphemous.CustomSettings { internal static class ModInfo { public const string MOD_ID = "Blasphemous.CustomSettings"; } }')
    Assert-Throws { Read-ReleaseGeneratedModInfo -LiteralPath $missingModInfo } 'Generated ModInfo must contain exactly one MOD_' 'incomplete generated ModInfo is refused'
    Assert-Throws { Read-ReleaseGeneratedModInfo -LiteralPath (Join-Path $testTemp 'does-not-exist.cs') } 'ModInfo' 'missing generated ModInfo is refused'

    $runtimeAssembly = [psobject].Assembly.Location
    $runtimeMetadata = Get-ReleaseAssemblyMetadata -LiteralPath $runtimeAssembly
    $runtimeName = [Reflection.AssemblyName]::GetAssemblyName($runtimeAssembly)
    $runtimeInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($runtimeAssembly)
    Assert-Equal $runtimeName.Name $runtimeMetadata.AssemblyName 'reads compiled assembly identity'
    Assert-Equal $runtimeName.Version.ToString() $runtimeMetadata.AssemblyVersion 'reads compiled assembly version'
    Assert-Equal $runtimeInfo.ProductVersion $runtimeMetadata.ProductVersion 'reads compiled product version without loading the assembly'
    Assert-Equal $runtimeInfo.FileVersion $runtimeMetadata.FileVersion 'reads compiled file version without loading the assembly'
    Assert-Equal $runtimeInfo.ProductVersion $runtimeMetadata.InformationalVersion 'reads compiled AssemblyInformationalVersionAttribute without loading the assembly'
    Assert-Equal $runtimeInfo.FileVersion $runtimeMetadata.CompiledFileVersion 'reads compiled AssemblyFileVersionAttribute without loading the assembly'

    $artifactParent = Join-Path $testTemp 'artifacts'
    [void][IO.Directory]::CreateDirectory($artifactParent)
    $good = New-SyntheticArtifactFixture -Parent $artifactParent
    $report = Test-ReleaseArtifacts -ProjectRoot $good.Root -Version '1.2.3+build.1848' -RestoredDataDll $good.DataPath
    Assert-Equal $good.ZipPath $report.ZipPath 'reports runtime ZIP'
    Assert-Equal $good.PackagePath $report.PackagePath 'reports explicitly packed nupkg'
    Assert-Equal 'Blasphemous.CustomSettings' $report.PackageId 'reports package identity'
    Assert-Equal '1.2.3+build.1848' $report.NuspecVersion 'nuspec retains raw release version including metadata'
    Assert-Equal $report.PluginSha256 $report.PackagePluginSha256 'package carries the freshly built plugin bytes'
    Assert-Equal (Get-ReleaseFileSha256 -LiteralPath $good.DocumentationPath) $report.PackageDocumentationSha256 'package carries the freshly generated XML documentation bytes'
    Assert-Equal 'data/Blasphemous.NewbieEltonLibs.dll,plugins/CustomSettings.dll' ($report.ZipEntries -join ',') 'runtime ZIP has exactly plugin and declared data'

    $bad = Copy-ArtifactFixture $good $artifactParent
    [IO.File]::WriteAllBytes((Join-Path $bad.Root 'Blasphemous.CustomSettings/bin/Release/CustomSettings.dll'), [Text.Encoding]::UTF8.GetBytes('stale replacement plugin'))
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'plugin' 'ZIP plugin must equal freshly built plugin'

    $bad = Copy-ArtifactFixture $good $artifactParent
    [IO.File]::WriteAllBytes($bad.DataPath, [Text.Encoding]::UTF8.GetBytes('different data'))
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'data' 'ZIP data must equal declared restored package content'

    $bad = Copy-ArtifactFixture $good $artifactParent
    $archive = [IO.Compression.ZipFile]::Open($bad.ZipPath, [IO.Compression.ZipArchiveMode]::Update)
    try { Write-ZipEntry $archive 'plugins/CustomSettings.pdb' ([byte[]](1, 2, 3)) } finally { $archive.Dispose() }
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'Unexpected runtime ZIP entries' 'runtime ZIP rejects symbols, docs, tests, and any extra entry'

    $bad = Copy-ArtifactFixture $good $artifactParent
    [IO.File]::WriteAllBytes((Join-Path $bad.PackageDirectory 'Blasphemous.CustomSettings.1.2.3.snupkg'), [byte[]](1, 2, 3))
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'single package' 'distribution directory rejects symbols or extra packages'

    $bad = Join-Path $artifactParent 'wrong-version'
    [void][IO.Directory]::CreateDirectory($bad)
    $wrong = New-SyntheticArtifactFixture -Parent $bad -Id 'Wrong.Id' -PackageVersion '1.2.3'
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $wrong.Root -Version '1.2.3+build.1848' -RestoredDataDll $wrong.DataPath } 'package identity|Unexpected package' 'package identity and filename are checked'
    $wrong = New-SyntheticArtifactFixture -Parent $bad -PackageVersion '9.9.9'
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $wrong.Root -Version '1.2.3+build.1848' -RestoredDataDll $wrong.DataPath } 'package filename|Expected' 'NuGet-normalized filename is checked'
    $wrong = New-SyntheticArtifactFixture -Parent $bad -Version '1.2.3' -PackageVersion '1.2.3'
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $wrong.Root -Version '1.2.3+build.1848' -RestoredDataDll $wrong.DataPath } 'nuspec|version' 'raw release version must reach nuspec'

    $bad = Copy-ArtifactFixture $good $artifactParent
    [IO.File]::WriteAllText($bad.DocumentationPath, '<doc><assembly><name>CustomSettings</name></assembly><members><member name="T:Changed.Docs" /></members></doc>')
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'generated XML documentation' 'packed XML documentation must equal the freshly generated file'

    $bad = Copy-ArtifactFixture $good $artifactParent
    $archive = [IO.Compression.ZipFile]::Open($bad.PackagePath, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $archive.GetEntry('lib/net35/CustomSettings.xml').Delete()
    } finally { $archive.Dispose() }
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'CustomSettings\.xml|XML documentation' 'package must carry generated CustomSettings.xml documentation'

    $bad = Copy-ArtifactFixture $good $artifactParent
    $archive = [IO.Compression.ZipFile]::Open($bad.PackagePath, [IO.Compression.ZipArchiveMode]::Update)
    try {
        Write-ZipEntry $archive 'lib/net35/Blasphemous.CustomSettings.Tests.dll' ([byte[]](1, 2, 3))
    } finally { $archive.Dispose() }
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'Unexpected package entries' 'package rejects test assemblies and any other unexpected entry'

    $bad = Copy-ArtifactFixture $good $artifactParent
    $archive = [IO.Compression.ZipFile]::Open($bad.PackagePath, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = $archive.GetEntry('Blasphemous.CustomSettings.nuspec')
        $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::UTF8)
        try { $nuspecText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $entry.Delete()
        Write-ZipEntry $archive 'Blasphemous.CustomSettings.nuspec' ([Text.Encoding]::UTF8.GetBytes(($nuspecText -replace 'version="3\.0\.1"', 'version="9.9.9"')))
    } finally { $archive.Dispose() }
    Assert-Throws { Test-ReleaseArtifacts -ProjectRoot $bad.Root -Version '1.2.3+build.1848' -RestoredDataDll $bad.DataPath } 'Blasphemous\.ModdingAPI' 'package dependency metadata must match the established contract'

    Write-Host '[DraftRelease] GitHub REST and GraphQL response parsing'
    $ok = ConvertFrom-GhIncludedResponse -StandardOutput ((New-GhHttpResponse 200 'OK' (New-GhRelease -Tag 'v1.2.3' -Draft $false)).StdOut) -ExitCode 0
    Assert-True $ok.Exists 'HTTP 200 with JSON is an existing published release'
    Assert-True (-not $ok.Release.draft) 'REST tag response parses the published draft flag'
    $missing = ConvertFrom-GhIncludedResponse -StandardOutput ((New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1)).StdOut -ExitCode 1
    Assert-True (-not $missing.Exists) 'HTTP 404 with nonzero gh exit is no published release'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput 'not HTTP' -ExitCode 1 } 'HTTP' 'unstructured gh failure is not absence'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput ((New-GhHttpResponse 500 'Server Error' ([pscustomobject]@{ message = 'oops' }) -ExitCode 1)).StdOut -ExitCode 1 } '500' 'HTTP 500 is an error, not absence'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput ((New-GhHttpResponse 200 'OK' ([pscustomobject]@{ draft = $false })).StdOut) -ExitCode 1 } 'exit code' 'nonzero gh exit with HTTP 200 is an error'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput ((New-GhHttpResponse 200 'OK' $null)).StdOut -ExitCode 0 } 'JSON' 'HTTP 200 with empty body is an error'

    $draftReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput (New-GhDraftReference -DatabaseId 9876543210 -IsDraft $true).StdOut -ExitCode 0
    Assert-True $draftReference.Exists 'real GraphQL draft-reference shape is found'
    Assert-Equal ([long]9876543210) $draftReference.DatabaseId 'GraphQL databaseId is retained as an integer'
    Assert-True $draftReference.IsDraft 'GraphQL isDraft true is retained'
    $noReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput (New-GhNoReleaseReference).StdOut -ExitCode 0
    Assert-True (-not $noReference.Exists) 'GraphQL null release is no draft reference'
    Assert-True ($null -eq $noReference.DatabaseId) 'absent GraphQL release has no databaseId'
    $nonDraftReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput (New-GhDraftReference -DatabaseId 42 -IsDraft $false).StdOut -ExitCode 0
    Assert-True $nonDraftReference.Exists 'GraphQL non-draft reference is parsed, not treated as absent'
    Assert-True (-not $nonDraftReference.IsDraft) 'GraphQL isDraft false is distinguished from true'
    $malformedGraphqlResponses = @(
        @{ Label = 'transport or authentication failure'; Response = [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated auth failure' }; Pattern = 'GraphQL draft lookup failed with exit code 1' },
        @{ Label = 'errors with a null release'; Response = (New-GhGraphqlResponse -Body '{"errors":[{"message":"Resource not accessible"}],"data":{"repository":{"release":null}}}'); Pattern = 'GraphQL draft lookup returned .*errors' },
        @{ Label = 'errors without data'; Response = (New-GhGraphqlResponse -Body '{"errors":[{"message":"Something went wrong"}]}'); Pattern = 'GraphQL draft lookup returned .*errors' },
        @{ Label = 'truncated JSON'; Response = (New-GhGraphqlResponse -Body '{"data":'); Pattern = 'GraphQL draft lookup.*JSON' },
        @{ Label = 'empty stdout'; Response = (New-GhGraphqlResponse -Body ''); Pattern = 'GraphQL draft lookup.*empty|GraphQL draft lookup.*JSON' },
        @{ Label = 'array root'; Response = (New-GhGraphqlResponse -Body '[]'); Pattern = 'GraphQL.*object' },
        @{ Label = 'missing data'; Response = (New-GhGraphqlResponse -Body '{}'); Pattern = 'data' },
        @{ Label = 'null data'; Response = (New-GhGraphqlResponse -Body '{"data":null}'); Pattern = 'data' },
        @{ Label = 'missing repository'; Response = (New-GhGraphqlResponse -Body '{"data":{}}'); Pattern = 'repository' },
        @{ Label = 'null repository'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":null}}'); Pattern = 'repository' },
        @{ Label = 'missing release property'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{}}}'); Pattern = 'release' },
        @{ Label = 'scalar release'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":"draft"}}}'); Pattern = 'release' },
        @{ Label = 'missing databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"isDraft":true}}}}'); Pattern = 'databaseId' },
        @{ Label = 'string databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":"42","isDraft":true}}}}'); Pattern = 'databaseId' },
        @{ Label = 'zero databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":0,"isDraft":true}}}}'); Pattern = 'databaseId' },
        @{ Label = 'negative databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":-1,"isDraft":true}}}}'); Pattern = 'databaseId' },
        @{ Label = 'fractional databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":4.2,"isDraft":true}}}}'); Pattern = 'databaseId' },
        @{ Label = 'missing isDraft'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":42}}}}'); Pattern = 'isDraft' },
        @{ Label = 'string isDraft'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":42,"isDraft":"true"}}}}'); Pattern = 'isDraft' }
    )
    foreach ($case in $malformedGraphqlResponses) {
        $null = Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput $case.Response.StdOut -ExitCode $case.Response.ExitCode } $case.Pattern "GraphQL $($case.Label) fails closed"
    }

    $zipPath = Join-Path $testTemp 'CustomSettings.zip'
    [IO.File]::WriteAllBytes($zipPath, [byte[]](1, 2, 3))
    $repository = 'acme/example'
    $expectedDraftQuery = 'query RepositoryReleaseByTag($owner: String!, $name: String!, $tagName: String!) { repository(owner: $owner, name: $name) { release(tagName: $tagName) { databaseId isDraft } } }'
    function Assert-DraftReferenceCall {
        param([string[]]$Arguments, [string]$Tag, [string]$Message)
        Assert-Equal 12 $Arguments.Count "$Message uses fixed arguments and separate variables"
        Assert-Equal 'api|graphql|--method|POST|-f' ($Arguments[0..4] -join '|') "$Message is a read-only GraphQL query invocation"
        Assert-Equal "query=$expectedDraftQuery" $Arguments[5] "$Message mirrors gh's draft lookup fields"
        Assert-Equal '-f' $Arguments[6] "$Message passes owner as a raw string field"
        Assert-Equal 'owner=acme' $Arguments[7] "$Message passes the repository owner separately"
        Assert-Equal '-f' $Arguments[8] "$Message passes name as a raw string field"
        Assert-Equal 'name=example' $Arguments[9] "$Message passes the repository name separately"
        Assert-Equal '-f' $Arguments[10] "$Message passes the literal tag as a raw string field"
        Assert-Equal "tagName=$Tag" $Arguments[11] "$Message binds the literal tag without interpolation"
    }

    Write-Host '[DraftRelease] new draft with build metadata uses REST published lookup, GraphQL draft lookup, and REST details'
    $tag = 'v1.2.3+build.1848'
    $created = New-GhRelease -Tag $tag -Draft $true -Name 'Custom Settings 1.2.3+build.1848' -Body '' -Assets @(New-GhAsset 100 'CustomSettings.zip')
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 0; StdOut = 'https://github.example/release/1'; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $created)
    )
    $result = Sync-DraftRelease -Tag $tag -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker
    Assert-Equal 'CreatedDraft' $result.Action 'new tag creates a draft'
    Assert-Equal 'Custom Settings 1.2.3+build.1848' $result.ReleaseTitle 'title passes the full tag-derived version including metadata'
    Assert-Equal 6 $fake.State.Calls.Count 'REST tags, GraphQL absent, create, REST tags, GraphQL draft, REST details'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/tags/v1.2.3%2Bbuild.1848' ($fake.State.Calls[0] -join '|') 'literal tag lookup is GET and percent-encodes plus'
    Assert-DraftReferenceCall $fake.State.Calls[1] $tag 'initial draft lookup'
    $create = $fake.State.Calls[2]
    Assert-Equal ('release|create|--repo|acme/example|--draft|--verify-tag|--title|Custom Settings 1.2.3+build.1848|--notes||v1.2.3+build.1848|' + $zipPath) ($create -join '|') 'create is draft-only, verifies the literal tag, and gets only the ZIP'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/tags/v1.2.3%2Bbuild.1848' ($fake.State.Calls[3] -join '|') 'read-back first checks the REST tag endpoint again'
    Assert-DraftReferenceCall $fake.State.Calls[4] $tag 'read-back draft lookup'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/42' ($fake.State.Calls[5] -join '|') 'read-back reads full draft details by GraphQL databaseId'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains '--prerelease' -or $_ -contains '--latest' -or $_ -contains 'edit' -or $_ -contains 'delete' -or $_ -contains 'delete-asset' })) 'no publish or prerelease-flag mutation'

    Write-Host '[DraftRelease] unexpected assets found after create are named and never deleted'
    $unexpectedCreated = New-GhRelease -Tag $tag -Draft $true -Name 'Custom Settings 1.2.3+build.1848' -Body '' -Assets @(
        (New-GhAsset 100 'CustomSettings.zip'),
        (New-GhAsset 101 'unexpected-after-create.bin')
    )
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 0; StdOut = 'https://github.example/release/1'; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $unexpectedCreated)
    )
    Assert-Throws { Sync-DraftRelease -Tag $tag -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'unexpected assets.*unexpected-after-create\.bin.*not deleted' 'unexpected assets after create are reported by name as retained'
    Assert-Equal 6 $fake.State.Calls.Count 'new-draft read-back mismatch stops without cleanup'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'edit' -or $_ -contains 'upload' })) 'unexpected assets after create are never deleted or published over'

    $duplicateCreated = New-GhRelease -Tag $tag -Draft $true -Name 'Custom Settings 1.2.3+build.1848' -Body '' -Assets @(
        (New-GhAsset 100 'CustomSettings.zip'),
        (New-GhAsset 101 'CustomSettings.zip')
    )
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 0; StdOut = 'https://github.example/release/1'; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $duplicateCreated)
    )
    Assert-Throws { Sync-DraftRelease -Tag $tag -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'exactly one fresh CustomSettings\.zip \(found 2\)' 'new-draft read-back requires exactly one fresh ZIP, not duplicate copies'
    Assert-Equal 6 $fake.State.Calls.Count 'duplicate expected assets after create stop without cleanup'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'edit' -or $_ -contains 'upload' })) 'duplicate assets after create are never deleted'

    Write-Host '[DraftRelease] published release is rejected before modification'
    $published = New-GhRelease -Tag 'v1.2.3' -Draft $false -Name 'Published title' -Assets @(New-GhAsset 5 'CustomSettings.zip')
    $fake = New-FakeGh @((New-GhHttpResponse 200 'OK' $published))
    Assert-Throws { Sync-DraftRelease -Tag 'v1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'published' 'published release is never modified'
    Assert-Equal 1 $fake.State.Calls.Count 'only the initial published REST GET occurred'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/tags/v1.2.3' ($fake.State.Calls[0] -join '|') 'published lookup is a read-only literal-tag REST GET'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'graphql' -or $_ -contains 'create' -or $_ -contains 'upload' -or $_ -contains 'edit' -or $_ -contains 'delete' })) 'published release receives no draft lookup or mutation'

    Write-Host '[DraftRelease] existing draft is found through GraphQL, read by id, and reused without touching unrelated state'
    $existingAssets = @((New-GhAsset 10 'CustomSettings.zip'), (New-GhAsset 11 'maintainer-notes.txt'), (New-GhAsset 12 'CustomSettings.pdb'))
    $before = New-GhRelease -Tag 'v2.0.0-rc.1+exp.sha.5114f85' -Draft $true -Prerelease $true -Name 'Maintainer own title' -Body "Existing notes`nsecond line" -Assets $existingAssets
    $afterAssets = @((New-GhAsset 20 'CustomSettings.zip'), (New-GhAsset 11 'maintainer-notes.txt'), (New-GhAsset 12 'CustomSettings.pdb'))
    $after = New-GhRelease -Tag 'v2.0.0-rc.1+exp.sha.5114f85' -Draft $true -Prerelease $true -Name 'Maintainer own title' -Body "Existing notes`nsecond line" -Assets $afterAssets
    $tag = 'v2.0.0-rc.1+exp.sha.5114f85'
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $before),
        [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $after)
    )
    $warnings = $null
    $result = Sync-DraftRelease -Tag $tag -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal 'UpdatedDraft' $result.Action 'existing draft reused'
    Assert-Equal 'Maintainer own title' $result.ExistingTitle 'existing title reported unchanged'
    Assert-Equal 'CustomSettings.pdb,maintainer-notes.txt' ($result.UnexpectedAssets -join ',') 'unexpected assets visibly reported in stable order'
    Assert-Equal 7 $fake.State.Calls.Count 'REST tags, GraphQL, REST details, upload, REST tags, GraphQL, REST details'
    Assert-DraftReferenceCall $fake.State.Calls[1] $tag 'existing draft lookup'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/42' ($fake.State.Calls[2] -join '|') 'existing draft is read by databaseId before upload'
    Assert-Equal ('release|upload|--clobber|--repo|acme/example|v2.0.0-rc.1+exp.sha.5114f85|' + $zipPath) ($fake.State.Calls[3] -join '|') 'only literal tag and expected ZIP are sent to clobber upload'
    Assert-DraftReferenceCall $fake.State.Calls[5] $tag 'read-back draft lookup'
    Assert-Equal 'api|--include|--method|GET|repos/acme/example/releases/42' ($fake.State.Calls[6] -join '|') 'read-back rereads full draft details by databaseId'
    Assert-True (($warnings | Out-String) -match 'maintainer-notes\.txt' -and ($warnings | Out-String) -match 'CustomSettings\.pdb') 'warning names every unexpected asset'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'create' -or $_ -contains 'edit' -or $_ -contains 'delete' -or $_ -contains 'delete-asset' })) 'draft reuse never edits or deletes existing release state'

    Write-Host '[DraftRelease] existing draft without the expected asset is reused and only receives the fresh ZIP'
    $emptyBefore = New-GhRelease -Tag '1.2.3' -Draft $true -Prerelease $true -Name 'Maintainer empty draft' -Body 'Keep these notes' -Assets @()
    $filledAfter = New-GhRelease -Tag '1.2.3' -Draft $true -Prerelease $true -Name 'Maintainer empty draft' -Body 'Keep these notes' -Assets @((New-GhAsset 30 'CustomSettings.zip'))
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $emptyBefore),
        [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $filledAfter)
    )
    $warnings = $null
    $result = Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Equal 'UpdatedDraft' $result.Action 'draft with no expected asset is reused'
    Assert-True (-not $result.ExistingExpectedAsset) 'result reports that no prior expected asset existed'
    $reportedUnexpected = @($result.UnexpectedAssets).Count
    Assert-Equal 0 $reportedUnexpected 'empty asset list reports no unexpected assets'
    Assert-True ($null -eq $warnings -or @($warnings).Count -eq 0) 'empty asset list produces no unexpected-asset warning'
    Assert-Equal 7 $fake.State.Calls.Count 'empty draft follows lookup, upload, and read-back only'
    Assert-Equal ('release|upload|--clobber|--repo|acme/example|1.2.3|' + $zipPath) ($fake.State.Calls[3] -join '|') 'the only mutation adds the fresh ZIP to the empty draft'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'create' -or $_ -contains 'edit' -or $_ -contains 'delete' -or $_ -contains 'delete-asset' })) 'empty draft title, notes, and prerelease choice are never edited'

    Write-Host '[DraftRelease] GraphQL or details failures never become absence or modification'
    $lookupFailures = @(
        @{ Label = 'GraphQL transport or authentication error'; Response = [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated auth failure' }; Pattern = 'GraphQL draft lookup failed with exit code 1' },
        @{ Label = 'GraphQL errors returned with exit zero'; Response = (New-GhGraphqlResponse -Body '{"errors":[{"message":"Resource not accessible"}],"data":{"repository":{"release":null}}}'); Pattern = 'GraphQL draft lookup returned .*errors' },
        @{ Label = 'malformed GraphQL JSON'; Response = (New-GhGraphqlResponse -Body '{"data":'); Pattern = 'GraphQL draft lookup.*JSON' },
        @{ Label = 'GraphQL response without release property'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{}}}'); Pattern = 'release' },
        @{ Label = 'GraphQL response with invalid databaseId'; Response = (New-GhGraphqlResponse -Body '{"data":{"repository":{"release":{"databaseId":"42","isDraft":true}}}}'); Pattern = 'databaseId' }
    )
    foreach ($case in $lookupFailures) {
        $fake = New-FakeGh @(
            (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
            $case.Response
        )
        $null = Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } $case.Pattern "$($case.Label) is not treated as absence"
        Assert-Equal 2 $fake.State.Calls.Count "$($case.Label) stops before create"
        Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'create' -or $_ -contains 'upload' -or $_ -contains 'edit' -or $_ -contains 'delete' })) "$($case.Label) makes no GitHub modification"
    }
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $false)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'non-draft|not a draft' 'a GraphQL non-draft answer after REST 404 is an inconsistency, not absence'
    Assert-Equal 2 $fake.State.Calls.Count 'inconsistent non-draft answer stops before create'
    $fake = New-FakeGh @((New-GhHttpResponse 200 'OK' (New-GhRelease -Tag '1.2.3' -Draft $true)))
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'unexpectedly returned a draft' 'the published-only REST tag endpoint returning a draft is not trusted as a reusable draft'
    Assert-Equal 1 $fake.State.Calls.Count 'inconsistent REST draft response causes no modification'
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'details.*(not found|disappeared)' 'a missing draft-details response is not absence'
    Assert-Equal 3 $fake.State.Calls.Count 'missing details stops before create or upload'
    $wrongDetails = New-GhRelease -Tag '1.2.3' -Draft $false
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $wrongDetails)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'not a draft' 'details that contradict the GraphQL draft reference are refused'
    Assert-Equal 3 $fake.State.Calls.Count 'contradictory details stop before create or upload'
    $otherIdDetails = New-GhRelease -Tag '1.2.3' -Draft $true
    $otherIdDetails.id = 43
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $otherIdDetails)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'id.*(databaseId|match)' 'details for a different release id are refused'
    Assert-Equal 3 $fake.State.Calls.Count 'wrong-id details stop before create or upload'

    Write-Host '[DraftRelease] malformed existing draft state fails before upload'
    $missingPrerelease = New-GhRelease -Tag '1.2.3' -Draft $true -Assets @((New-GhAsset 10 'CustomSettings.zip'))
    [void]$missingPrerelease.PSObject.Properties.Remove('prerelease')
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $missingPrerelease)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'prerelease flag' 'an ambiguous prerelease flag is refused before modification'
    Assert-Equal 3 $fake.State.Calls.Count 'only published lookup, GraphQL reference, and draft details occurred for malformed prerelease state'
    $missingAssets = New-GhRelease -Tag '1.2.3' -Draft $true
    [void]$missingAssets.PSObject.Properties.Remove('assets')
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $missingAssets)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'missing .assets.' 'missing assets cannot be mistaken for an empty list'
    Assert-Equal 3 $fake.State.Calls.Count 'only published lookup, GraphQL reference, and draft details occurred for missing assets'

    Write-Host '[DraftRelease] unexpected case variant is reported and never replaced'
    $variant = New-GhRelease -Tag '1.2.3' -Draft $true -Assets @((New-GhAsset 10 'customsettings.zip'), (New-GhAsset 11 'keep.txt'))
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $variant)
    )
    $warnings = $null
    $variantError = $null
    try {
        Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
    } catch {
        $variantError = $_
    }
    Assert-True ($null -ne $variantError) 'a differently cased unexpected asset is refused rather than replaced'
    Assert-Match $variantError.Exception.Message 'case variant' 'case-variant refusal explains why the draft was not modified'
    Assert-Equal 3 $fake.State.Calls.Count 'case-variant draft was only read, never uploaded to'
    Assert-True (($warnings | Out-String) -match 'customsettings\.zip' -and ($warnings | Out-String) -match 'keep\.txt') 'case-variant unexpected assets were visibly reported'

    Write-Host '[DraftRelease] successful upload with changed readback still fails and retains the draft'
    $before = New-GhRelease -Tag '1.2.3' -Draft $true -Prerelease $true -Name 'Original title' -Body 'Original notes' -Assets @((New-GhAsset 10 'CustomSettings.zip'), (New-GhAsset 11 'keep.txt'))
    $drifted = New-GhRelease -Tag '1.2.3' -Draft $true -Prerelease $true -Name 'Changed by someone else' -Body 'Original notes' -Assets @((New-GhAsset 20 'CustomSettings.zip'), (New-GhAsset 11 'keep.txt'))
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $before),
        [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $drifted)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'title changed unexpectedly' 'readback drift fails overall instead of claiming preserved state'
    Assert-Equal 7 $fake.State.Calls.Count 'lookup, upload, and read-back only'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'edit' -or $_ -contains 'delete' -or $_ -contains 'delete-asset' -or $_ -contains '--draft=false' })) 'readback drift triggers no automatic repair or publication'

    $before = New-GhRelease -Tag '1.2.3' -Draft $true -Assets @((New-GhAsset 10 'CustomSettings.zip'), (New-GhAsset 11 'keep.txt'))
    $unexpectedDrift = New-GhRelease -Tag '1.2.3' -Draft $true -Assets @((New-GhAsset 20 'CustomSettings.zip'))
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $before),
        [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $unexpectedDrift)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker -WarningAction SilentlyContinue } 'Unexpected assets.*changed.*before.*keep\.txt.*after.*<none>' 'unexpected-asset drift names both before and after state and fails overall'
    Assert-Equal 7 $fake.State.Calls.Count 'unexpected-asset drift is reported after read-back without repair'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'edit' -or $_ -contains 'delete' -or $_ -contains 'delete-asset' })) 'unexpected-asset drift never triggers cleanup'

    Write-Host '[DraftRelease] upload failure is retained and never cleaned up'
    $before = New-GhRelease -Tag '1.2.3-rc.1' -Draft $true -Prerelease $true -Assets @((New-GhAsset 10 'CustomSettings.zip'), (New-GhAsset 11 'keep.txt'))
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhDraftReference -DatabaseId 42 -IsDraft $true),
        (New-GhHttpResponse 200 'OK' $before),
        [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated transport failure' }
    )
    $message = Assert-Throws { Sync-DraftRelease -Tag '1.2.3-rc.1' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'not atomic|retained' 'clobber failure reports non-atomic risk and retained draft'
    Assert-Match $message 'missing|incomplete|inspection' 'failure warns the expected asset may be lost or incomplete'
    Assert-Equal 4 $fake.State.Calls.Count 'no read-back or cleanup call after failed upload'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'delete-asset' -or $_ -contains 'edit' })) 'failure does not delete or publish draft'

    Write-Host '[DraftRelease] create failure and readback failures retain the draft'
    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'simulated create failure' }
    )
    $message = Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'retained|may have been created' 'create failure reports possible retained draft'
    Assert-Match $message 'incomplete|inspection' 'create failure warns draft may be incomplete'
    Assert-Equal 3 $fake.State.Calls.Count 'create failure performs no cleanup'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'delete-asset' -or $_ -contains 'edit' })) 'create failure never cleans up or publishes'

    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 0; StdOut = 'https://github.example/release/1'; StdErr = '' },
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhGraphqlResponse -Body '{"errors":[{"message":"simulated GraphQL failure"}]}' )
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'GraphQL draft lookup returned .*errors|retained' 'GraphQL read-back failure after create fails the operation without cleanup'
    Assert-Equal 5 $fake.State.Calls.Count 'GraphQL read-back failure stops after REST tags and GraphQL, with no cleanup'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'edit' -or $_ -contains '--draft=false' })) 'GraphQL read-back failure never deletes or publishes the created draft'

    $fake = New-FakeGh @(
        (New-GhHttpResponse 404 'Not Found' ([pscustomobject]@{ message = 'Not Found' }) -ExitCode 1),
        (New-GhNoReleaseReference),
        [pscustomobject]@{ ExitCode = 0; StdOut = 'https://github.example/release/1'; StdErr = '' },
        (New-GhHttpResponse 503 'Unavailable' ([pscustomobject]@{ message = 'temporarily unavailable' }) -ExitCode 1)
    )
    Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'read.?back|503|retained' 'failed readback fails the operation without cleanup'
    Assert-Equal 4 $fake.State.Calls.Count 'readback failure keeps created draft untouched'
    Assert-True (-not ($fake.State.Calls | Where-Object { $_ -contains 'delete' -or $_ -contains 'edit' })) 'readback failure never deletes or publishes'

    Write-Host '[DraftRelease] invalid inputs cause no GitHub effect'
    foreach ($invalidTag in @('V1.2.3', '1.2.3-01', 'v1.2.3+build.1 ', "1.2.3`n", '1.2.3;echo')) {
        $fake = New-FakeGh @()
        $null = Assert-Throws { Sync-DraftRelease -Tag $invalidTag -ProjectFile $projectFile -ZipPath $zipPath -Repository $repository -GhInvoker $fake.Invoker } 'Invalid release tag' 'invalid tag fails before gh'
        Assert-Equal 0 $fake.State.Calls.Count 'invalid tag made no gh call'
    }
    foreach ($badRepository in @('acme', 'acme/example;echo', '--hostname/evil', 'acme/example name')) {
        $fake = New-FakeGh @()
        $null = Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $zipPath -Repository $badRepository -GhInvoker $fake.Invoker } 'Repository' 'invalid repository fails before gh'
        Assert-Equal 0 $fake.State.Calls.Count 'invalid repository made no gh call'
    }
    $otherZip = Join-Path $testTemp 'Other.zip'
    [IO.File]::WriteAllBytes($otherZip, [byte[]](1, 2, 3))
    $fake = New-FakeGh @()
    $null = Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath $otherZip -Repository $repository -GhInvoker $fake.Invoker } 'CustomSettings\.zip' 'only expected asset filename is accepted'
    Assert-Equal 0 $fake.State.Calls.Count 'wrong asset made no gh call'
    $fake = New-FakeGh @()
    $null = Assert-Throws { Sync-DraftRelease -Tag '1.2.3' -ProjectFile $projectFile -ZipPath (Join-Path $testTemp 'missing/CustomSettings.zip') -Repository $repository -GhInvoker $fake.Invoker } 'CustomSettings\.zip' 'missing ZIP fails before gh'
    Assert-Equal 0 $fake.State.Calls.Count 'missing ZIP made no gh call'

    Write-Host '[NativeProcess] argument-list invocation stays out of a shell'
    $native = Invoke-NativeProcess -FilePath 'git' -Arguments @('--version')
    Assert-Equal 0 $native.ExitCode 'native invocation reports exit code'
    Assert-Match $native.StdOut '^git version ' 'native stdout is captured'
    $failedNative = Invoke-NativeProcess -FilePath 'git' -Arguments @('rev-parse', '--verify', '--quiet', 'refs/tags/dsh-release-probe-does-not-exist-xyz')
    Assert-True ($failedNative.ExitCode -ne 0) 'native failures are returned, not swallowed'

    Write-Host '[Workflow] static release contract'
    $workflowPath = Join-Path $repositoryRoot '.github/workflows/release.yml'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $repositoryRoot '.github/workflows/build.yml'))) 'legacy monolith build workflow is retired'
    Assert-True (Test-Path -LiteralPath $workflowPath -PathType Leaf) 'release workflow exists'
    $workflow = Get-Content -LiteralPath $workflowPath -Raw
    # This suite loads every helper into its own process, so exercising the
    # loaded functions cannot reveal a missing dot-source in the workflow.
    # Run the verify step's literal dot-sources in a fresh pwsh against its
    # normal Test-ReleaseArtifacts path and a synthetic artifact layout.
    $verifyStepMatch = [regex]::Match($workflow, '(?ms)^      - name: Verify fresh runtime ZIP and explicit package\r?\n(?<step>.*?)(?=^      - name:|\z)')
    if (-not $verifyStepMatch.Success) { throw 'Could not locate the verify-artifacts step in the release workflow.' }
    $verifyRunMatch = [regex]::Match($verifyStepMatch.Groups['step'].Value, '(?ms)^        run: \|\r?\n(?<run>.*)\z')
    if (-not $verifyRunMatch.Success) { throw 'Could not locate the verify-artifacts pwsh run block.' }
    $verifyRunLines = foreach ($line in ($verifyRunMatch.Groups['run'].Value -split '\r?\n')) {
        if ($line -eq '') { '' } elseif ($line.StartsWith('          ')) { $line.Substring(10) } else { throw "Unexpected verify-artifacts run indentation: $line" }
    }
    $verifyTokens = $null
    $verifyErrors = $null
    $verifyAst = [System.Management.Automation.Language.Parser]::ParseInput(($verifyRunLines -join "`n"), [ref]$verifyTokens, [ref]$verifyErrors)
    if ($verifyErrors.Count -gt 0) { throw "Could not parse the as-written verify-artifacts run block: $($verifyErrors[0].Message)" }
    $verifyDotSources = @($verifyAst.FindAll({
        $args[0] -is [System.Management.Automation.Language.CommandAst] -and
        $args[0].InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
    }, $true) | ForEach-Object { $_.Extent.Text })
    Assert-True ($verifyDotSources.Count -gt 0) 'as-written verify step contains PowerShell dot-source commands to exercise'
    $verifyFixture = New-SyntheticArtifactFixture -Parent $testTemp
    $fixtureTools = Join-Path $verifyFixture.Root '.github/release-tools'
    [void][IO.Directory]::CreateDirectory($fixtureTools)
    Get-ChildItem -LiteralPath $releaseDirectory -Filter '*.ps1' -File | Copy-Item -Destination $fixtureTools
    $verifyProbePath = Join-Path $verifyFixture.Root 'invoke-as-written-verify.ps1'
    $verifyProbeLines = [Collections.Generic.List[string]]::new()
    $verifyProbeLines.Add('$ErrorActionPreference = ''Stop''')
    $verifyProbeLines.Add('Set-Location -LiteralPath $PSScriptRoot')
    $verifyProbeLines.Add('$env:RELEASE_VERSION = ''1.2.3+build.1848''')
    foreach ($dotSource in $verifyDotSources) { $verifyProbeLines.Add($dotSource) }
    $verifyProbeLines.Add('$report = Test-ReleaseArtifacts -ProjectRoot (Get-Location).Path -Version $env:RELEASE_VERSION -RestoredDataDll (Join-Path $PSScriptRoot ''restored/Blasphemous.NewbieEltonLibs.dll'')')
    $verifyProbeLines.Add('[Console]::Out.WriteLine("AS_WRITTEN_VERIFY_REPORT zip=$($report.RuntimeZipSha256) package=$($report.PackageSha256)")')
    [IO.File]::WriteAllText($verifyProbePath, (($verifyProbeLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
    $verifyProbe = Invoke-NativeProcess -FilePath (Get-Process -Id $PID).Path -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $verifyProbePath)
    if ($verifyProbe.ExitCode -ne 0) {
        throw "Fresh pwsh failed using the verify step's as-written dot-sources (exit $($verifyProbe.ExitCode)).`nSTDOUT: $($verifyProbe.StdOut)`nSTDERR: $($verifyProbe.StdErr)"
    }
    Assert-Equal 0 $verifyProbe.ExitCode 'fresh pwsh runs Test-ReleaseArtifacts using only the verify step as-written dot-sources'
    Assert-Match $verifyProbe.StdOut 'AS_WRITTEN_VERIFY_REPORT zip=[0-9a-f]{64} package=[0-9a-f]{64}' 'fresh pwsh reports verified runtime ZIP and explicit package digests through the normal Test-ReleaseArtifacts path'
    Assert-Match $workflow '(?m)^on:\r?\n\s+push:\r?\n\s+tags:\r?\n\s+-\s+[''"]\*\*[''"]\s*$' 'only wildcard tag pushes trigger'
    Assert-True ($workflow -notmatch '(?m)^\s+(branches|branches-ignore|paths|paths-ignore|workflow_dispatch|schedule|pull_request|workflow_run):') 'no branch, path, manual, or other triggers'
    Assert-Match $workflow '(?ms)^permissions:\r?\n\s+contents:\s+read\s*$.*?^jobs:' 'top-level default is contents read'
    Assert-Equal 2 ([regex]::Matches($workflow, '(?m)^\s+[a-z-]+:\s+write\s*$').Count) 'release workflow has exactly two write scopes: draft contents and NuGet OIDC'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s+contents:\s+write\s*$').Count) 'only one job-level contents write grant'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s+id-token:\s+write\s*$').Count) 'only one job-level id-token write grant'
    foreach ($forbidden in @('packages:\s*write', 'continue-on-error', 'gh release edit', 'gh release delete', '--prerelease', '--latest', 'actions/create-release', '--api-key', 'secrets\.NUGET_API_KEY', 'secrets\.NUGET_TOKEN', 'secrets\.NUGET_PASSWORD', 'dotnet nuget', 'nuget push', '--allow-insecure-connections')) {
        Assert-True ($workflow -notmatch $forbidden) "workflow does not contain $forbidden"
    }
    $jobsSection = [regex]::Match($workflow, '(?ms)^jobs:\r?\n(?<jobs>.*)\z').Groups['jobs'].Value
    $jobMatches = [regex]::Matches($jobsSection, '(?ms)^  (?<name>[a-z0-9-]+):\r?\n(?<body>.*?)(?=^  [a-z0-9-]+:\r?\n|\z)')
    $jobs = @{}
    foreach ($jobMatch in $jobMatches) {
        $jobs[$jobMatch.Groups['name'].Value] = $jobMatch.Value
    }
    Assert-Equal 'prepare-draft,publish-nuget' (($jobs.Keys | Sort-Object) -join ',') 'release workflow has distinct draft-preparation and authenticated-publication jobs'
    $prepareJob = $jobs['prepare-draft']
    $publishJob = $jobs['publish-nuget']
    Assert-Match $prepareJob '(?m)^    permissions:\r?\n      contents:\s+write\s*$' 'job that prepares the draft receives only the contents write scope'
    Assert-True ($prepareJob -notmatch 'id-token|secrets\.|NUGET_|NuGet/login|dotnet nuget|nuget push') 'draft preparation and build job has no OIDC authority, configuration secret, or NuGet publication command'
    Assert-Match $workflow 'git.*fetch|ReleaseAncestry' 'workflow performs an explicit fresh ancestry check'
    Assert-Match $workflow 'fetch-depth:\s*0' 'checkout has full history'
    Assert-Equal 2 ([regex]::Matches($workflow, '(?m)^\s+persist-credentials:\s+false\s*$').Count) 'neither checkout persists credentials'
    Assert-Equal 2 ([regex]::Matches($workflow, '(?m)^\s+uses:\s+actions/checkout@v7\s*$').Count) 'both checkouts use the maintained template-baseline major version'
    Assert-Match $workflow '(?m)^\s+uses:\s+actions/setup-dotnet@v6\s*$' 'setup-dotnet uses the maintained template-baseline major version'
    Assert-Equal 2 ([regex]::Matches($workflow, '(?m)^\s+uses:\s+actions/setup-dotnet@v6\s*$').Count) 'both build and publish jobs pin the maintained setup-dotnet major version'
    Assert-True ($workflow -notmatch 'uses:\s*actions/(checkout|setup-dotnet)@v4\b') 'workflow does not retain the superseded v4 actions'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s+GH_TOKEN:\s+\$\{\{\s*github\.token\s+\}\}\s*$').Count) 'short-lived github.token is scoped to one step'
    $jobHeader = ($workflow -split '(?m)^\s+steps:\s*$', 2)[0]
    Assert-True ($jobHeader -notmatch '(?m)^\s+GH_TOKEN:') 'no job-level token environment'
    Assert-Match $workflow 'dotnet restore' 'restores before build'
    Assert-Match $workflow 'dotnet build.*(--configuration|["'']?--configuration) Release' 'builds Release configuration'
    Assert-Match $workflow 'dotnet build[\s\S]*?-p:DeployToGame=false' 'build disables game deployment'
    Assert-Match $workflow 'dotnet build[\s\S]*?-p:GeneratePackageOnBuild=false' 'build disables automatic pack'
    Assert-Match $workflow 'dotnet test[\s\S]*?--no-build' 'tests the built Release solution without rebuilding'
    Assert-Match $workflow 'dotnet pack[\s\S]*?--no-build[\s\S]*?--no-restore' 'explicit pack uses already built outputs'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s*dotnet pack\b').Count) 'packs explicitly exactly once'
    foreach ($verb in @('build', 'test', 'pack')) {
        $commandLines = @($workflow -split '\r?\n' | Where-Object { $_ -match "^\s*dotnet $verb\b" })
        Assert-Equal 1 $commandLines.Count "exactly one release command invokes dotnet $verb"
        Assert-True ($commandLines[0] -cmatch '(?:^|\s)-p:IncludeSourceRevisionInInformationalVersion=false(?:\s|$)') "release-only dotnet $verb explicitly keeps SourceRevisionId out of informational/product versions in a real Git checkout"
    }
    Assert-True ($workflow -cnotmatch '-p:IncludeSourceRevisionInInformationalVersion=true') 'workflow never enables source-revision rewriting of the tag-derived informational version'
    Assert-Match $workflow 'Test-ReleaseArtifacts' 'fresh runtime and package provenance are checked before GitHub'
    Assert-Match $workflow '\$metadataReport = Test-ReleaseMetadata -ProjectRoot \(Get-Location\)\.Path -Version \$env:RELEASE_VERSION' 'generated ModInfo and compiled assembly metadata are checked against the observed normalization'
    Assert-Equal 2 ([regex]::Matches($workflow, '(?m)^\s*\$ancestry = Resolve-ReleaseAncestry\b').Count) 'fresh origin/main ancestry is checked before build and again before GitHub draft handling'
    $revalidationIndex = $workflow.LastIndexOf('$ancestry = Resolve-ReleaseAncestry')
    $artifactVerificationIndex = $workflow.IndexOf('$report = Test-ReleaseArtifacts')
    $metadataVerificationIndex = $workflow.IndexOf('$metadataReport = Test-ReleaseMetadata')
    $githubEffectIndex = $workflow.IndexOf('$result = Sync-DraftRelease')
    Assert-True ($metadataVerificationIndex -gt $artifactVerificationIndex -and $metadataVerificationIndex -lt $revalidationIndex) 'metadata provenance is checked after artifact checks and before final ancestry revalidation'
    Assert-True ($revalidationIndex -gt $artifactVerificationIndex -and $revalidationIndex -lt $githubEffectIndex) 'ancestry is freshly revalidated after local verification and immediately before the only GitHub effect'

    Assert-Match $prepareJob '(?ms)^    outputs:\r?\n      release-version:\s+\$\{\{\s*steps\.release\.outputs\.version\s*\}\}\r?\n      package-sha256:\s+\$\{\{\s*steps\.verify-artifacts\.outputs\.package-sha256\s*\}\}\s*$' 'draft job exports the tag-derived version and verified nupkg digest for publication'
    Assert-Match $prepareJob '(?m)^\s+id:\s+release\s*$' 'validated metadata step exposes its tag-derived version output'
    Assert-Match $prepareJob '(?m)^\s+id:\s+verify-artifacts\s*$' 'artifact verification step exposes its nupkg digest output'
    Assert-Match $prepareJob '\$metadata = Resolve-ReleaseMetadata' 'version output comes from tag validation'
    Assert-Match $prepareJob '"version=\$\(\$metadata\.Version\)" \| Out-File -FilePath \$env:GITHUB_OUTPUT' 'job output receives only validated tag-derived version text'
    Assert-Match $prepareJob '\$report = Test-ReleaseArtifacts' 'artifact verification report is retained for output'
    Assert-Match $prepareJob '"package-sha256=\$\(\$report\.PackageSha256\)" \| Out-File -FilePath \$env:GITHUB_OUTPUT' 'job output receives the digest computed after package verification'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s+uses:\s+actions/upload-artifact@v7\s*$').Count) 'only one artifact upload exists'
    Assert-Equal 1 ([regex]::Matches($workflow, '(?m)^\s+uses:\s+actions/download-artifact@v8\s*$').Count) 'only one artifact download exists'
    Assert-Match $prepareJob '(?ms)uses:\s+actions/upload-artifact@v7\s*\r?\n\s+with:\s*\r?\n\s+name:\s+nuget-package\s*\r?\n\s+path:\s+artifacts/release/package/\*\.nupkg\s*\r?\n\s+if-no-files-found:\s+error\s*\r?\n\s+retention-days:\s+1\s*\r?\n\s+overwrite:\s+true\s*$' 'artifact transfer carries only the verified nupkg with fail-closed upload and one-day retention'
    $uploadIndex = $prepareJob.IndexOf('uses: actions/upload-artifact@v7')
    Assert-True ($uploadIndex -gt $githubEffectIndex) 'nupkg is offered to the publisher only after draft preparation succeeds'
    Assert-True ($workflow.IndexOf('  publish-nuget:') -gt $workflow.IndexOf('  prepare-draft:')) 'publication is ordered after the complete draft job'

    Assert-Match $publishJob '(?m)^    needs:\s+prepare-draft\s*$' 'publisher runs only after successful draft preparation'
    Assert-Match $publishJob '(?ms)^    permissions:\r?\n      contents:\s+read\r?\n      id-token:\s+write\s*$' 'only the publishing job gets OIDC authority with read-only repository contents'
    Assert-True ($publishJob -notmatch 'GH_TOKEN|github\.token|contents:\s*write|packages:\s*write|Sync-DraftRelease|gh release|--draft|--prerelease|dotnet (restore|build|test|pack)') 'publisher never rebuilds, republishes GitHub state, or receives repository write authority'
    Assert-Equal 4 ([regex]::Matches($publishJob, '(?m)^\s+if:\s+steps\.nuget-config\.outputs\.enabled == ''true''\s*$').Count) 'only artifact download, validation, login, and push are gated on configured username'
    Assert-Equal 4 ([regex]::Matches($publishJob, '(?m)^\s+if:').Count) 'publisher has no unconditional, always(), or failure() step overrides'
    Assert-True ($publishJob -notmatch 'always\(\)|failure\(\)|cancelled\(\)|contains\s*\(') 'publisher steps cannot run on failure or branch on prerelease state'
    $publishSteps = @{}
    foreach ($stepMatch in [regex]::Matches($publishJob, '(?ms)^      - name:\s*(?<name>[^\r\n]+)\r?\n(?<body>.*?)(?=^      - name:|\z)')) {
        $publishSteps[$stepMatch.Groups['name'].Value] = $stepMatch.Value
    }
    Assert-Equal 7 $publishSteps.Count 'publisher consists only of tooling checkout, pinned SDK setup, configuration gate, artifact handling, validation, login, and push'

    $checkoutStep = $publishSteps['Check out release tooling without persisted credentials']
    Assert-Match $checkoutStep '(?ms)uses:\s+actions/checkout@v7\s*\r?\n\s+with:\s*\r?\n\s+persist-credentials:\s+false\s*$' 'publisher checks out only the tagged tooling without persisting credentials'
    $setupStep = $publishSteps['Set up .NET 10 SDK for the NuGet client']
    Assert-Match $setupStep '(?m)^\s+uses:\s+actions/setup-dotnet@v6\s*$' 'publisher pins the maintained official setup-dotnet action'
    Assert-Match $setupStep '(?m)^\s+dotnet-version:\s+10\.0\.x\s*$' 'publisher pins the maintained .NET 10 SDK family for NuGet client output'
    Assert-True ($setupStep -notmatch 'secrets\.|github\.token|NUGET_|id-token|contents:\s*write') 'publisher SDK setup receives no credentials or authority beyond job defaults'
    Assert-True ($publishJob.IndexOf('uses: actions/setup-dotnet@v6') -gt $publishJob.IndexOf('uses: actions/checkout@v7') -and $publishJob.IndexOf('uses: actions/setup-dotnet@v6') -lt $publishJob.IndexOf('id: nuget-config')) 'publisher sets up its pinned SDK before the configuration gate and any credential use'
    $configStep = $publishSteps['Check optional NuGet configuration']
    Assert-True ($configStep -notmatch '^\s+if:' -or $configStep -notmatch '(?m)^\s+if:') 'configuration check always runs after successful draft preparation so it can warn when absent'
    Assert-Match $configStep '(?m)^\s+id:\s+nuget-config\s*$' 'configuration check exposes a step output'
    Assert-Match $configStep 'NUGET_USERNAME:\s+\$\{\{\s*secrets\.NUGET_USERNAME\s*\}\}' 'configuration gate reads only the repository NuGet username setting'
    Assert-True ($configStep -notmatch 'Write-Host|Write-Output|echo|NUGET_API_KEY') 'configuration check neither prints the username nor touches API key material'
    Assert-Match $configStep '\$configuration = Resolve-ReleaseNuGetConfiguration -UserName \$env:NUGET_USERNAME' 'configuration gate delegates absence and presence handling to the tested helper'
    Assert-Match $configStep '"enabled=\$\(\$configuration\.Enabled\.ToString\(\)\.ToLowerInvariant\(\)\)" \| Out-File -FilePath \$env:GITHUB_OUTPUT' 'configuration gate publishes only a boolean enabled flag'

    $downloadStep = $publishSteps['Download validated NuGet package artifact']
    Assert-Match $downloadStep '(?m)^\s+if:\s+steps\.nuget-config\.outputs\.enabled == ''true''\s*$' 'artifact download is skipped without configured username'
    Assert-Match $downloadStep '(?ms)uses:\s+actions/download-artifact@v8\s*\r?\n\s+with:\s*\r?\n\s+name:\s+nuget-package\s*\r?\n\s+path:\s+artifacts/nuget\s*$' 'publisher downloads only the same-run verified nupkg artifact'
    Assert-True ($downloadStep -notmatch 'github-token|repository:|run-id:|pattern:|path:\s*\*') 'artifact download cannot cross runs, workflows, or repositories'

    $validateStep = $publishSteps['Verify downloaded package identity, metadata, and digest']
    Assert-Match $validateStep '(?m)^\s+if:\s+steps\.nuget-config\.outputs\.enabled == ''true''\s*$' 'package validation is skipped without configured username'
    Assert-Match $validateStep 'RELEASE_VERSION:\s+\$\{\{\s*needs\.prepare-draft\.outputs\.release-version\s*\}\}' 'publisher validates against the version exported by the draft job'
    Assert-Match $validateStep 'EXPECTED_PACKAGE_SHA256:\s+\$\{\{\s*needs\.prepare-draft\.outputs\.package-sha256\s*\}\}' 'publisher validates against the digest exported by the draft job'
    Assert-Match $validateStep '\$report = Test-ReleaseNuGetPackage -PackageDirectory \./artifacts/nuget -Version \$env:RELEASE_VERSION -ExpectedSha256 \$env:EXPECTED_PACKAGE_SHA256' 'publisher validates artifact filename, identity, XML docs, dependencies, and digest before login'
    Assert-Match $validateStep 'prerelease package can become public and persist on NuGet while the GitHub Release is still a draft' 'workflow documents that a published prerelease NuGet package can be public while GitHub remains a draft'
    Assert-True ($validateStep -notmatch 'secrets\.|NuGet/login|dotnet nuget|--api-key') 'pre-login package validation uses no credentials'

    $loginStep = $publishSteps['Authenticate to NuGet with OIDC trusted publishing']
    Assert-Match $loginStep '(?m)^\s+id:\s+nuget-login\s*$' 'trusted-publishing login has a step id for its short-lived output'
    Assert-Match $loginStep '(?m)^\s+if:\s+steps\.nuget-config\.outputs\.enabled == ''true''\s*$' 'OIDC login is skipped when username is absent'
    Assert-Match $loginStep '(?ms)uses:\s+NuGet/login@v1\s*\r?\n\s+with:\s*\r?\n\s+user:\s+\$\{\{\s*secrets\.NUGET_USERNAME\s*\}\}\s*$' 'official NuGet OIDC login receives only the configured username'
    Assert-Equal 1 ([regex]::Matches($workflow, 'uses:\s+NuGet/login@v1\s*$', 'Multiline').Count) 'only the dedicated publishing job invokes NuGet OIDC login'

    $pushStep = $publishSteps['Push validated package with short-lived NuGet API key']
    Assert-Match $pushStep '(?m)^\s+if:\s+steps\.nuget-config\.outputs\.enabled == ''true''\s*$' 'push is skipped when username is absent'
    Assert-Match $pushStep '(?m)^\s+NUGET_API_KEY:\s+\$\{\{\s*steps\.nuget-login\.outputs\.NUGET_API_KEY\s*\}\}\s*$' 'only the push step receives the short-lived login output, through the environment'
    Assert-Equal 2 ([regex]::Matches($workflow, 'NUGET_API_KEY').Count) 'short-lived API key name appears only as the environment key and its sole login-output mapping in the workflow'
    Assert-True ($pushStep -notmatch 'secrets\.|--api-key|--allow-insecure-connections|nuget\.org/v3/index\.json' ) 'push step neither reads a stored key, passes command-line credentials, nor chooses an insecure or alternate source in YAML'
    Assert-Match $pushStep '\$result = Publish-ReleaseNuGetPackage -PackageDirectory \./artifacts/nuget -Version \$env:RELEASE_VERSION -ExpectedSha256 \$env:EXPECTED_PACKAGE_SHA256' 'push revalidates the same artifact and delegates concise outcome handling to the helper'
    Assert-Match $pushStep 'switch \(\$result\.Outcome\)' 'workflow distinguishes helper outcomes explicitly'
    Assert-Match $pushStep "'Pushed'" 'only the observed pushed outcome is reported as a successful push'
    Assert-Match $pushStep "'AlreadyExists'" 'occupied normalized version has its own warning-and-skip branch'
    Assert-Equal 2 ([regex]::Matches($publishJob, 'secrets\.NUGET_USERNAME').Count) 'the username secret is exposed only to the configuration check and official login action'
    Assert-True ($publishJob -notmatch 'Write-(Host|Output|Warning)[^\r\n]*(NUGET_USERNAME|NUGET_API_KEY|secrets\.)') 'publisher never logs a configuration or authentication value'

    $validationPath = Join-Path $repositoryRoot '.github/workflows/validation.yml'
    $validation = Get-Content -LiteralPath $validationPath -Raw
    Assert-Match $validation '(?ms)^permissions:\r?\n\s+contents:\s+read\s*$.*?^jobs:' 'ordinary validation retains read-only top-level default'
    Assert-True ($validation -notmatch '(?m)^\s{4}permissions:') 'ordinary validation grants no job-level write or OIDC permissions'
    Assert-True ($validation -notmatch '(?i)id-token|secrets\.|NUGET_|NuGet/login|upload-artifact|continue-on-error|:\s*write\b') 'ordinary validation retains no secrets, publication actions, artifact handoff, or write scopes'

    Write-Host "PASS: $script:assertions assertions."
} finally {
    if (Test-Path -LiteralPath $testTemp) {
        Remove-Item -LiteralPath $testTemp -Recurse -Force
    }
}
