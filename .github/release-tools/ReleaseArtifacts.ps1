Set-StrictMode -Version Latest
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:ReleasePackageId = 'Blasphemous.CustomSettings'
$script:ReleaseProjectTitle = 'Custom Settings'
$script:ReleaseCompany = 'NewbieElton'
$script:ReleaseAssemblyName = 'CustomSettings'
$script:RuntimePluginEntry = 'plugins/CustomSettings.dll'
$script:RuntimeDataEntry = 'data/Blasphemous.NewbieEltonLibs.dll'

function Get-ExpectedPackageFileName {
    <#
    .SYNOPSIS
    Returns the nupkg filename for the observed release tool normalization.

    .DESCRIPTION
    With Windows and .NET SDK 10.0.401, pack wrote the raw tag-derived version
    (including +metadata) into the nuspec, but NuGet omitted build metadata from
    the package filename. Prerelease text was retained. The workflow selects a
    floating 10.0.x SDK, so other patches are not assumed to behave identically:
    artifact verification compares the actual filename with this observed
    mapping and fails visibly if the toolchain's normalization differs.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Version
    )
    $normalization = Get-ObservedReleaseNormalization -Version $Version
    "$($script:ReleasePackageId).$($normalization.PackageFileVersion).nupkg"
}

function Read-ReleaseGeneratedModInfo {
    <#
    .SYNOPSIS
    Reads the four string constants from the generated Release ModInfo source.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$LiteralPath
    )
    $fullPath = [IO.Path]::GetFullPath($LiteralPath)
    if (-not [IO.File]::Exists($fullPath)) {
        throw "Generated ModInfo was not found: $fullPath"
    }
    $text = [IO.File]::ReadAllText($fullPath)
    $values = @{}
    foreach ($constant in @('MOD_ID', 'MOD_NAME', 'MOD_AUTHOR', 'MOD_VERSION')) {
        $pattern = '\b' + [regex]::Escape($constant) + '\s*=\s*"(?<value>[^"\r\n]*)"\s*;'
        $found = [regex]::Matches($text, $pattern)
        if ($found.Count -ne 1) {
            throw "Generated ModInfo must contain exactly one $constant string constant; found $($found.Count)."
        }
        $values[$constant] = $found[0].Groups['value'].Value
    }
    [pscustomobject]@{
        Id = $values['MOD_ID']
        Name = $values['MOD_NAME']
        Author = $values['MOD_AUTHOR']
        Version = $values['MOD_VERSION']
    }
}

function ConvertFrom-ReleaseAssemblyAttributeString {
    <#
    .SYNOPSIS
    Decodes the fixed string argument of an assembly-level metadata attribute.

    .DESCRIPTION
    A CustomAttribute blob starts with the 0x0001 prolog, followed by a
    compressed-length UTF-8 string and a two-byte named-argument count. The
    generated version attributes have no named arguments, so any additional or
    missing bytes are rejected instead of being silently ignored.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [byte[]]$Blob
    )
    if ($Blob.Length -lt 5 -or $Blob[0] -ne 1 -or $Blob[1] -ne 0) {
        throw 'Assembly attribute blob has a malformed prolog or is truncated.'
    }
    $first = [int]$Blob[2]
    if (($first -band 0x80) -eq 0) {
        $length = $first
        $offset = 3
    } elseif (($first -band 0xE0) -eq 0x80) {
        if ($Blob.Length -lt 6) { throw 'Assembly attribute compressed string length prefix is truncated.' }
        $length = (($first -band 0x3F) -shl 8) -bor [int]$Blob[3]
        $offset = 4
    } elseif (($first -band 0xE0) -eq 0xC0) {
        if ($Blob.Length -lt 8) { throw 'Assembly attribute compressed string length prefix is truncated.' }
        $length = (($first -band 0x1F) -shl 24) -bor ([int]$Blob[3] -shl 16) -bor ([int]$Blob[4] -shl 8) -bor [int]$Blob[5]
        $offset = 6
    } else {
        throw 'Assembly attribute compressed string length prefix is invalid.'
    }
    if ($length -gt ($Blob.Length - $offset - 2)) {
        throw "Assembly attribute string length $length is truncated."
    }
    if ($Blob.Length -ne ($offset + $length + 2)) {
        throw 'Assembly attribute blob has unexpected trailing bytes.'
    }
    if ($Blob[$offset + $length] -ne 0 -or $Blob[$offset + $length + 1] -ne 0) {
        throw 'Assembly attribute blob has unexpected trailing named arguments.'
    }
    try {
        $encoding = [Text.UTF8Encoding]::new($false, $true)
        return $encoding.GetString($Blob, $offset, $length)
    } catch {
        throw "Assembly attribute string is not valid UTF-8: $($_.Exception.Message)"
    }
}

function Get-ReleaseAssemblyMetadata {
    <#
    .SYNOPSIS
    Reads compiled assembly identity, version attributes, and Win32
    version-resource fields without loading the plugin or its dependencies.

    .DESCRIPTION
    The metadata tables are inspected read-only. InformationalVersion and
    CompiledFileVersion come directly from the compiled assembly-level custom
    attributes; FileVersion and ProductVersion come from FileVersionInfo. This
    makes an SDK-injected SourceRevisionId visible to release verification
    rather than accepting it as the tag-derived version.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$LiteralPath
    )
    $fullPath = [IO.Path]::GetFullPath($LiteralPath)
    if (-not [IO.File]::Exists($fullPath)) {
        throw "Compiled Release plugin was not found: $fullPath"
    }
    $stream = $null
    $pe = $null
    try {
        $assemblyName = [Reflection.AssemblyName]::GetAssemblyName($fullPath)
        $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($fullPath)
        $stream = [IO.File]::OpenRead($fullPath)
        $pe = [System.Reflection.PortableExecutable.PEReader]::new($stream)
        $metadata = [System.Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($pe)
        $informationalName = 'System.Reflection.AssemblyInformationalVersionAttribute'
        $fileVersionName = 'System.Reflection.AssemblyFileVersionAttribute'
        $attributeValues = @{}
        foreach ($handle in $metadata.CustomAttributes) {
            $attribute = $metadata.GetCustomAttribute($handle)
            if ($attribute.Parent.Kind.ToString() -cne 'AssemblyDefinition') { continue }
            if ($attribute.Constructor.Kind.ToString() -cne 'MemberReference') { continue }
            $member = $metadata.GetMemberReference([System.Reflection.Metadata.MemberReferenceHandle]$attribute.Constructor)
            if ($member.Parent.Kind.ToString() -cne 'TypeReference') { continue }
            $attributeType = $metadata.GetTypeReference([System.Reflection.Metadata.TypeReferenceHandle]$member.Parent)
            $attributeName = "$($metadata.GetString($attributeType.Namespace)).$($metadata.GetString($attributeType.Name))"
            if ($attributeName -cne $informationalName -and $attributeName -cne $fileVersionName) { continue }
            if ($attributeValues.ContainsKey($attributeName)) {
                throw "Compiled assembly contains more than one $attributeName."
            }
            $attributeValues[$attributeName] = ConvertFrom-ReleaseAssemblyAttributeString -Blob $metadata.GetBlobBytes($attribute.Value)
        }
        foreach ($requiredName in @($informationalName, $fileVersionName)) {
            if (-not $attributeValues.ContainsKey($requiredName)) {
                throw "Compiled assembly does not contain $requiredName."
            }
        }
    } catch {
        throw "Could not read compiled Release plugin metadata from '$fullPath': $($_.Exception.Message)"
    } finally {
        if ($null -ne $pe) { $pe.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
    if ($null -eq $assemblyName -or $null -eq $assemblyName.Name -or $null -eq $assemblyName.Version) {
        throw "Compiled Release plugin has no readable assembly identity: $fullPath"
    }
    [pscustomobject]@{
        AssemblyName = $assemblyName.Name
        AssemblyVersion = $assemblyName.Version.ToString()
        FileVersion = $versionInfo.FileVersion
        CompiledFileVersion = $attributeValues[$fileVersionName]
        ProductVersion = $versionInfo.ProductVersion
        InformationalVersion = $attributeValues[$informationalName]
        ProductName = $versionInfo.ProductName
        CompanyName = $versionInfo.CompanyName
        FileDescription = $versionInfo.FileDescription
        OriginalFilename = $versionInfo.OriginalFilename
    }
}

function Test-ReleaseMetadata {
    <#
    .SYNOPSIS
    Verifies the generated ModInfo and compiled plugin against the observed
    release-version normalization.

    .DESCRIPTION
    This binds the checked-in build inputs to the fresh Release plugin that is
    already byte-compared with both the runtime ZIP and the packed nupkg. Raw
    tag-derived versions must reach generated MOD_VERSION, compiled
    informational/product version, and the nuspec. Assembly and file versions
    must have the observed numeric mapping. The expected values describe what
    was observed with SDK 10.0.401; a different normalization is a visible
    failure for review, not something this helper silently accepts.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot,

        [Parameter(Mandatory)]
        [string]$Version
    )
    $root = (Resolve-Path -LiteralPath $ProjectRoot).Path
    $expected = Get-ObservedReleaseNormalization -Version $Version
    $modInfoPath = Join-Path $root 'Blasphemous.CustomSettings/obj/Release/ModInfo.cs'
    $pluginPath = Join-Path $root 'Blasphemous.CustomSettings/bin/Release/CustomSettings.dll'
    $modInfo = Read-ReleaseGeneratedModInfo -LiteralPath $modInfoPath
    $assembly = Get-ReleaseAssemblyMetadata -LiteralPath $pluginPath

    $expectedModInfo = [ordered]@{
        Id = $script:ReleasePackageId
        Name = $script:ReleaseProjectTitle
        Author = $script:ReleaseCompany
        Version = $expected.ModInfoVersion
    }
    foreach ($propertyName in $expectedModInfo.Keys) {
        $actualValue = $modInfo.$propertyName
        if ($actualValue -cne $expectedModInfo[$propertyName]) {
            throw "Generated ModInfo $propertyName is '$actualValue'; expected '$($expectedModInfo[$propertyName])' for release version '$Version'."
        }
    }

    $expectedAssembly = [ordered]@{
        AssemblyName = $script:ReleaseAssemblyName
        AssemblyVersion = $expected.AssemblyVersion
        FileVersion = $expected.FileVersion
        CompiledFileVersion = $expected.FileVersion
        ProductVersion = $expected.ProductVersion
        InformationalVersion = $expected.InformationalVersion
        ProductName = $script:ReleaseProjectTitle
        CompanyName = $script:ReleaseCompany
        FileDescription = $script:ReleasePackageId
        OriginalFilename = "$($script:ReleaseAssemblyName).dll"
    }
    foreach ($propertyName in $expectedAssembly.Keys) {
        $actualValue = $assembly.$propertyName
        if ($actualValue -cne $expectedAssembly[$propertyName]) {
            throw "Compiled Release plugin $propertyName is '$actualValue'; expected '$($expectedAssembly[$propertyName])' under the observed release normalization for version '$Version'."
        }
    }

    [pscustomobject]@{
        Version = $Version
        ModInfoPath = $modInfoPath
        ModInfoId = $modInfo.Id
        ModInfoName = $modInfo.Name
        ModInfoAuthor = $modInfo.Author
        ModInfoVersion = $modInfo.Version
        BuiltPluginPath = $pluginPath
        AssemblyName = $assembly.AssemblyName
        AssemblyVersion = $assembly.AssemblyVersion
        FileVersion = $assembly.FileVersion
        CompiledFileVersion = $assembly.CompiledFileVersion
        ProductVersion = $assembly.ProductVersion
        InformationalVersion = $assembly.InformationalVersion
        ProductName = $assembly.ProductName
        CompanyName = $assembly.CompanyName
        FileDescription = $assembly.FileDescription
        OriginalFilename = $assembly.OriginalFilename
    }
}

function Get-DeclaredRestoredDataFile {
    <#
    .SYNOPSIS
    Locates the restored Blasphemous.NewbieEltonLibs runtime data DLL using the
    version declared by the project and the package folders recorded by restore.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot
    )
    $root = (Resolve-Path -LiteralPath $ProjectRoot).Path
    $projectFile = Join-Path $root 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'
    $assetsFile = Join-Path $root 'Blasphemous.CustomSettings/obj/project.assets.json'
    if (-not [IO.File]::Exists($projectFile)) {
        throw "Project file was not found: $projectFile"
    }
    if (-not [IO.File]::Exists($assetsFile)) {
        throw "Restore output was not found: $assetsFile"
    }

    $project = [Xml.XmlDocument]::new()
    $project.XmlResolver = $null
    $project.Load($projectFile)
    $declaredNode = $project.SelectSingleNode("/*[local-name()='Project']/*[local-name()='PropertyGroup']/*[local-name()='NewbieEltonLibsVersion']")
    if ($null -eq $declaredNode -or [string]::IsNullOrWhiteSpace($declaredNode.InnerText)) {
        throw 'The project does not declare NewbieEltonLibsVersion.'
    }
    $declaredVersion = $declaredNode.InnerText.Trim()
    $libraryKey = "Blasphemous.NewbieEltonLibs/$declaredVersion"

    $assets = Get-Content -LiteralPath $assetsFile -Raw | ConvertFrom-Json -ErrorAction Stop
    $restoredLibrary = @($assets.libraries.PSObject.Properties | Where-Object { $_.Name -ieq $libraryKey })
    if ($restoredLibrary.Count -eq 0) {
        throw "The declared runtime dependency '$libraryKey' is not present in the restored assets."
    }
    if ($null -eq $assets.packageFolders) {
        throw 'Restore did not record any package folders.'
    }
    foreach ($folder in @($assets.packageFolders.PSObject.Properties.Name)) {
        $candidate = Join-Path ([IO.Path]::GetFullPath($folder)) "blasphemous.newbieeltonlibs/$declaredVersion/lib/net35/Blasphemous.NewbieEltonLibs.dll"
        if ([IO.File]::Exists($candidate)) {
            return $candidate
        }
    }
    throw "The declared restored runtime data DLL for '$libraryKey' was not found in any package folder."
}

function Get-ReleaseFileSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LiteralPath)
    $stream = [IO.File]::OpenRead($LiteralPath)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [Convert]::ToHexString($sha.ComputeHash($stream)).ToLowerInvariant()
    } finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Get-ReleaseZipEntrySha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][IO.Compression.ZipArchiveEntry]$Entry)
    $stream = $Entry.Open()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [Convert]::ToHexString($sha.ComputeHash($stream)).ToLowerInvariant()
    } finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Test-ReleaseArtifacts {
    <#
    .SYNOPSIS
    Fails unless the runtime ZIP and explicit nupkg have the expected provenance.

    .DESCRIPTION
    The runtime ZIP must contain exactly two file entries: a plugin byte-for-byte
    equal to the freshly built Release plugin, and data byte-for-byte equal to
    the declared restored runtime dependency. Tests, symbols, XML docs, and
    stale files therefore cannot enter the runtime payload.

    The distribution directory must contain exactly one nupkg. Its filename uses
    the observed NuGet normalization (build metadata omitted), its nuspec keeps
    the raw tag-derived version and project title, and its packed plugin equals
    the freshly built assembly. The nupkg is checked locally and is never an
    input to the GitHub draft helper.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot,

        [Parameter(Mandatory)]
        [string]$Version,

        [string]$RestoredDataDll = ''
    )

    $root = (Resolve-Path -LiteralPath $ProjectRoot).Path
    if ([string]::IsNullOrWhiteSpace($RestoredDataDll)) {
        $RestoredDataDll = Get-DeclaredRestoredDataFile -ProjectRoot $root
    }
    $restoredData = [IO.Path]::GetFullPath($RestoredDataDll)
    $builtPlugin = Join-Path $root 'Blasphemous.CustomSettings/bin/Release/CustomSettings.dll'
    $runtimeZip = Join-Path $root 'publish/CustomSettings.zip'
    $packageDirectory = Join-Path $root 'artifacts/release/package'
    foreach ($inputFile in @($builtPlugin, $restoredData, $runtimeZip)) {
        if (-not [IO.File]::Exists($inputFile)) {
            throw "Required Release artifact was not found: $inputFile"
        }
    }
    if (-not [IO.Directory]::Exists($packageDirectory)) {
        throw "Explicit package output directory was not found: $packageDirectory"
    }

    $pluginSha256 = Get-ReleaseFileSha256 -LiteralPath $builtPlugin
    $dataSha256 = Get-ReleaseFileSha256 -LiteralPath $restoredData
    $expectedEntries = [ordered]@{
        'plugins/CustomSettings.dll' = @{ Path = $builtPlugin; Sha256 = $pluginSha256; Label = 'freshly built plugin' }
        'data/Blasphemous.NewbieEltonLibs.dll' = @{ Path = $restoredData; Sha256 = $dataSha256; Label = 'declared restored data' }
    }

    $archive = [IO.Compression.ZipFile]::OpenRead($runtimeZip)
    try {
        $actualNames = @($archive.Entries | ForEach-Object { $_.FullName })
        $unexpected = @($actualNames | Where-Object { -not $expectedEntries.Contains($_) })
        $missing = @($expectedEntries.Keys | Where-Object { $actualNames -cnotcontains $_ })
        if ($archive.Entries.Count -ne 2 -or $unexpected.Count -ne 0 -or $missing.Count -ne 0) {
            throw "Unexpected runtime ZIP entries. Expected exactly: $($expectedEntries.Keys -join ', '). Actual: $($actualNames -join ', ')."
        }
        foreach ($entryName in $expectedEntries.Keys) {
            $matches = @($archive.Entries | Where-Object { $_.FullName -ceq $entryName })
            if ($matches.Count -ne 1) {
                throw "Runtime ZIP must contain exactly one '$entryName' entry."
            }
            $entry = $matches[0]
            $expected = $expectedEntries[$entryName]
            $expectedLength = (Get-Item -LiteralPath $expected.Path).Length
            $entrySha256 = Get-ReleaseZipEntrySha256 -Entry $entry
            if ($entry.Length -ne $expectedLength -or $entrySha256 -cne $expected.Sha256) {
                throw "Runtime ZIP entry '$entryName' does not match its $($expected.Label) source. Expected $($expected.Sha256) ($expectedLength bytes), got $entrySha256 ($($entry.Length) bytes)."
            }
        }
    } finally {
        $archive.Dispose()
    }

    $packageItems = @(Get-ChildItem -LiteralPath $packageDirectory -Force)
    if ($packageItems.Count -ne 1 -or $packageItems[0].PSIsContainer -or $packageItems[0].Extension -ine '.nupkg') {
        $found = if ($packageItems.Count -eq 0) { '<none>' } else { ($packageItems.Name -join ', ') }
        throw "Expected a single package file, the explicitly packed nupkg and no symbols or extras. Found: $found"
    }
    $package = $packageItems[0]
    $expectedPackageName = Get-ExpectedPackageFileName -Version $Version
    if ($package.Name -cne $expectedPackageName) {
        throw "Unexpected package filename '$($package.Name)'; expected '$expectedPackageName' for the NuGet-normalized release version."
    }

    $packageArchive = [IO.Compression.ZipFile]::OpenRead($package.FullName)
    try {
        $nuspecEntries = @($packageArchive.Entries | Where-Object { $_.FullName -cmatch '\A[^/]+\.nuspec\z' })
        if ($nuspecEntries.Count -ne 1) {
            throw "Expected exactly one nuspec in the explicitly packed nupkg; found $($nuspecEntries.Count)."
        }
        $reader = [IO.StreamReader]::new($nuspecEntries[0].Open(), [Text.Encoding]::UTF8)
        try {
            $nuspecText = $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
        }
        $nuspec = [Xml.XmlDocument]::new()
        $nuspec.XmlResolver = $null
        $nuspec.LoadXml($nuspecText)
        $idNode = $nuspec.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='id']")
        $versionNode = $nuspec.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='version']")
        $titleNode = $nuspec.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='title']")
        if ($null -eq $idNode -or $null -eq $versionNode -or $null -eq $titleNode) {
            throw 'The package nuspec does not contain the expected identity, version, and title metadata.'
        }
        $packageId = $idNode.InnerText
        $nuspecVersion = $versionNode.InnerText
        $packageTitle = $titleNode.InnerText
        if ($packageId -cne $script:ReleasePackageId) {
            throw "Unexpected package identity '$packageId'; expected '$($script:ReleasePackageId)'."
        }
        if ($nuspecVersion -cne $Version) {
            throw "The package nuspec version '$nuspecVersion' does not preserve the raw tag-derived release version '$Version'."
        }
        if ($packageTitle -cne $script:ReleaseProjectTitle) {
            throw "Unexpected package title '$packageTitle'; expected '$($script:ReleaseProjectTitle)'."
        }

        $packedPlugins = @($packageArchive.Entries | Where-Object { $_.FullName -ceq 'lib/net35/CustomSettings.dll' })
        if ($packedPlugins.Count -ne 1) {
            throw 'The package must contain exactly one packed plugin at lib/net35/CustomSettings.dll.'
        }
        $packagePluginSha256 = Get-ReleaseZipEntrySha256 -Entry $packedPlugins[0]
        if ($packagePluginSha256 -cne $pluginSha256) {
            throw "The plugin inside the package does not match the freshly built Release plugin. Built $pluginSha256, packed $packagePluginSha256."
        }
        [string[]]$packageEntries = @($packageArchive.Entries | ForEach-Object { $_.FullName } | Sort-Object)
    } finally {
        $packageArchive.Dispose()
    }

    [pscustomobject]@{
        ZipPath = $runtimeZip
        RuntimeZipSha256 = Get-ReleaseFileSha256 -LiteralPath $runtimeZip
        ZipEntries = @($expectedEntries.Keys | Sort-Object)
        PluginSha256 = $pluginSha256
        DataSha256 = $dataSha256
        RestoredDataDll = $restoredData
        PackagePath = $package.FullName
        PackageSha256 = Get-ReleaseFileSha256 -LiteralPath $package.FullName
        PackageId = $packageId
        NuspecVersion = $nuspecVersion
        PackageTitle = $packageTitle
        PackagePluginSha256 = $packagePluginSha256
        PackageEntries = $packageEntries
    }
}
