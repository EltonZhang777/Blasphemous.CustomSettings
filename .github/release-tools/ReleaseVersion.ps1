Set-StrictMode -Version Latest

# SemVer 2.0.0 grammar (https://semver.org/#is-there-a-suggested-regular-expression-regex-to-check-a-semver-string),
# with one optional lowercase v before the version. \A and \z are deliberate:
# .NET's $ also matches before a trailing newline. All character classes are
# ASCII; no Unicode digit class or case-insensitive option is used.
$script:ReleaseVersionPattern = '\A(?<version>v?(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-(?:(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?(?:\+(?:[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?)\z'

function ConvertTo-ReleaseVersion {
    <#
    .SYNOPSIS
    Validates a release tag as full SemVer 2.0.0 with at most one leading v.

    .OUTPUTS
    The literal Tag and the Version override obtained by removing only that
    lowercase prefix. Prerelease and build-metadata text is retained verbatim.
    No assembly or package normalization is performed here.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Tag
    )

    if ($null -eq $Tag) {
        throw [ArgumentException]::new('Invalid release tag: a full SemVer 2.0.0 string is required.')
    }
    $match = [regex]::Match(
        $Tag,
        $script:ReleaseVersionPattern,
        [Text.RegularExpressions.RegexOptions]::CultureInvariant
    )
    if (-not $match.Success) {
        throw [ArgumentException]::new('Invalid release tag: expected full SemVer 2.0.0 with at most one optional leading lowercase v.')
    }

    $version = $match.Groups['version'].Value
    if ($version.StartsWith('v', [StringComparison]::Ordinal)) {
        $version = $version.Substring(1)
    }
    [pscustomobject]@{
        Tag = $Tag
        Version = $version
    }
}

function Get-ObservedReleaseNormalization {
    <#
    .SYNOPSIS
    Describes the tool-specific mappings observed for a tag-derived version.

    .DESCRIPTION
    These values were observed on Windows with .NET SDK 10.0.401 and PowerShell
    7.6.11, including in a clean real Git checkout. They are not a claim about
    every SDK covered by the workflow's floating 10.0.x selection. In a Git
    checkout this SDK otherwise appends SourceRevisionId to the compiled
    informational/product version; the release-only build, test, and pack
    commands pass the standard IncludeSourceRevisionInInformationalVersion=false
    property to keep the raw tag-derived value. The release verifier compares
    real generated ModInfo and compiled assembly metadata with this object, so
    different normalization in another toolchain fails visibly for review.

    Generated ModInfo, the nuspec, informational/product metadata, and the
    release title keep the raw tag-derived version. Assembly and file versions
    use major.minor.patch.0. Only the package filename omits build metadata;
    its prerelease text is retained.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Version
    )

    $parsed = ConvertTo-ReleaseVersion -Tag $Version
    if ($parsed.Version -cne $Version) {
        throw 'Get-ObservedReleaseNormalization expects the tag-derived version without a leading v.'
    }
    $withoutMetadata = ($Version -split '\+', 2)[0]
    $numericCore = ($withoutMetadata -split '-', 2)[0]
    $parts = $numericCore.Split('.')
    if ($parts.Count -ne 3) {
        throw 'The validated release version did not have three numeric core components.'
    }
    $numeric = "$($parts[0]).$($parts[1]).$($parts[2]).0"

    [pscustomobject]@{
        Version = $Version
        AssemblyVersion = $numeric
        FileVersion = $numeric
        InformationalVersion = $Version
        ProductVersion = $Version
        ModInfoVersion = $Version
        NuspecVersion = $Version
        PackageFileVersion = $withoutMetadata
    }
}

function Resolve-ReleaseMetadata {
    <#
    .SYNOPSIS
    Derives the release-only version override and draft title from a tag and
    the project's checked-in Title. Reading metadata never modifies the project.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Tag,

        [Parameter(Mandatory)]
        [string]$ProjectFile
    )

    $parsed = ConvertTo-ReleaseVersion -Tag $Tag
    $resolvedProject = [IO.Path]::GetFullPath($ProjectFile)
    if (-not [IO.File]::Exists($resolvedProject)) {
        throw "Project file was not found: $resolvedProject"
    }

    $document = [Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    $document.Load($resolvedProject)
    # SDK-style projects have no XML namespace; local-name also handles legacy ones.
    $titleNode = $document.SelectSingleNode("/*[local-name()='Project']/*[local-name()='PropertyGroup']/*[local-name()='Title']")
    if ($null -eq $titleNode -or [string]::IsNullOrWhiteSpace($titleNode.InnerText)) {
        throw 'The project must declare a non-blank msbuild Title property.'
    }
    $projectTitle = $titleNode.InnerText.Trim()
    if ($projectTitle -match '[\x00-\x1F\x7F]') {
        throw 'The project Title cannot contain control characters.'
    }

    [pscustomobject]@{
        Tag = $parsed.Tag
        Version = $parsed.Version
        ProjectTitle = $projectTitle
        ReleaseTitle = "$projectTitle $($parsed.Version)"
    }
}
