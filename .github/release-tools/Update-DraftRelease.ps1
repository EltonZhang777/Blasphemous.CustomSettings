#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Invoke-NativeProcess.ps1')

function ConvertFrom-GhIncludedResponse {
    # Only HTTP 200 with exit 0 is an existing release. Only HTTP 404 with a
    # nonzero exit is confirmed absence. Every other response fails closed.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$StandardOutput,
        [Parameter(Mandatory)][int]$ExitCode,
        [Parameter(Mandatory)][string]$Context
    )
    $statusMatch = [regex]::Match(
        $StandardOutput,
        '\AHTTP/\S+\s+(?<status>[0-9]{3})[^\r\n]*\r?\n(?<rest>[\s\S]*)\z'
    )
    if (-not $statusMatch.Success) {
        throw "$Context returned no parseable HTTP status and headers; refusing to guess whether a release exists."
    }
    $status = [int]$statusMatch.Groups['status'].Value
    # The status line consumed its own CRLF. A response with no header fields
    # therefore starts with the single remaining blank-line CRLF; responses
    # with headers end their header block with CRLF CRLF.
    $separator = [regex]::Match($statusMatch.Groups['rest'].Value, '\A\r?\n|\r?\n\r?\n')
    if (-not $separator.Success) {
        throw "$Context returned an HTTP status but no complete header terminator."
    }
    $body = $statusMatch.Groups['rest'].Value.Substring($separator.Index + $separator.Length)
    if ($status -eq 404 -and $ExitCode -ne 0) {
        return [pscustomobject]@{ Status = $status; Exists = $false; Release = $null }
    }
    if ($status -ne 200 -or $ExitCode -ne 0) {
        throw "$Context failed with exit code $ExitCode and HTTP status $status; refusing to guess whether a release exists."
    }
    try {
        $release = ConvertFrom-Json -InputObject $body -ErrorAction Stop
    } catch {
        throw "$Context returned HTTP 200 but its JSON body could not be parsed."
    }
    if ($null -eq $release -or $release -isnot [pscustomobject]) {
        throw "$Context returned HTTP 200 but not a single release JSON object."
    }
    [pscustomobject]@{ Status = $status; Exists = $true; Release = $release }
}

function ConvertFrom-GhDraftReferenceResponse {
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$StandardOutput,
        [Parameter(Mandatory)][int]$ExitCode
    )
    if ($ExitCode -ne 0) {
        throw "GitHub GraphQL draft lookup failed with exit code $ExitCode; refusing to guess whether a release exists."
    }
    if ([string]::IsNullOrWhiteSpace($StandardOutput)) {
        throw 'GitHub GraphQL draft lookup returned empty output; refusing to guess whether a release exists.'
    }
    try {
        $document = ConvertFrom-Json -InputObject $StandardOutput -ErrorAction Stop
    } catch {
        throw 'GitHub GraphQL draft lookup returned output that is not valid JSON.'
    }
    if ($null -eq $document -or $document -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup did not return one JSON object.'
    }
    $errorsProperty = $document.PSObject.Properties['errors']
    if ($null -ne $errorsProperty -and $null -ne $errorsProperty.Value) {
        throw 'GitHub GraphQL draft lookup returned errors; refusing to guess whether a release exists.'
    }
    $dataProperty = $document.PSObject.Properties['data']
    if ($null -eq $dataProperty -or $dataProperty.Value -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup is missing an object data property.'
    }
    $repositoryProperty = $dataProperty.Value.PSObject.Properties['repository']
    if ($null -eq $repositoryProperty -or $repositoryProperty.Value -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup is missing an object repository property.'
    }
    $releaseProperty = $repositoryProperty.Value.PSObject.Properties['release']
    if ($null -eq $releaseProperty) {
        throw 'GitHub GraphQL draft lookup is missing the release property.'
    }
    $release = $releaseProperty.Value
    if ($null -eq $release) {
        return [pscustomobject]@{ Exists = $false; DatabaseId = $null; IsDraft = $false }
    }
    if ($release -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup release property must be null or an object.'
    }
    $idProperty = $release.PSObject.Properties['databaseId']
    if ($null -eq $idProperty -or -not (($idProperty.Value -is [int] -or $idProperty.Value -is [long]) -and $idProperty.Value -gt 0)) {
        throw 'GitHub GraphQL draft lookup has no unambiguous positive integer databaseId.'
    }
    $draftProperty = $release.PSObject.Properties['isDraft']
    if ($null -eq $draftProperty -or $draftProperty.Value -isnot [bool]) {
        throw 'GitHub GraphQL draft lookup has no unambiguous boolean isDraft.'
    }
    [pscustomobject]@{
        Exists = $true
        DatabaseId = [long]$idProperty.Value
        IsDraft = [bool]$draftProperty.Value
    }
}

function ConvertTo-ReleaseRepository {
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Repository)
    if ($Repository -cnotmatch '\A[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?/[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?\z') {
        throw "Repository must be an explicit owner/name pair, not '$Repository'."
    }
    $parts = $Repository.Split('/')
    $repositoryParts = [pscustomobject]@{ FullName = $Repository; Owner = $parts[0]; Name = $parts[1] }
    $repositoryParts.PSTypeNames.Insert(0, 'CustomSettings.ReleaseRepository')
    return $repositoryParts
}

function ConvertTo-ReleaseSnapshot {
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowNull()]$Release,
        [Parameter(Mandatory)][string]$ExpectedTag,
        [Parameter(Mandatory)][string]$Context
    )
    if ($null -eq $Release -or $Release -isnot [pscustomobject]) {
        throw "$Context response is not one release object; refusing to modify it."
    }
    $idProperty = $Release.PSObject.Properties['id']
    if ($null -eq $idProperty -or -not (($idProperty.Value -is [int] -or $idProperty.Value -is [long]) -and $idProperty.Value -gt 0)) {
        throw "$Context has no unambiguous positive integer id; refusing to modify it."
    }
    $tagProperty = $Release.PSObject.Properties['tag_name']
    if ($null -eq $tagProperty -or $tagProperty.Value -isnot [string] -or $tagProperty.Value -cne $ExpectedTag) {
        $actualTag = if ($null -eq $tagProperty) { '<missing>' } else { [string]$tagProperty.Value }
        throw "$Context returned tag '$actualTag' instead of literal '$ExpectedTag'; refusing to modify it."
    }
    $draftProperty = $Release.PSObject.Properties['draft']
    if ($null -eq $draftProperty -or $draftProperty.Value -isnot [bool]) {
        throw "$Context has no unambiguous draft flag; refusing to modify it."
    }
    foreach ($propertyName in @('name', 'body', 'assets')) {
        if ($null -eq $Release.PSObject.Properties[$propertyName]) {
            throw "$Context is missing '$propertyName'; refusing to modify a release whose state cannot be verified."
        }
    }
    $prereleaseProperty = $Release.PSObject.Properties['prerelease']
    if ($null -eq $prereleaseProperty -or $prereleaseProperty.Value -isnot [bool]) {
        throw "$Context has no unambiguous prerelease flag; refusing to modify it."
    }
    $nameProperty = $Release.PSObject.Properties['name']
    if ($null -ne $nameProperty.Value -and $nameProperty.Value -isnot [string]) {
        throw "$Context has an ambiguous title value; refusing to modify it."
    }
    $bodyProperty = $Release.PSObject.Properties['body']
    if ($null -ne $bodyProperty.Value -and $bodyProperty.Value -isnot [string]) {
        throw "$Context has ambiguous notes; refusing to modify them."
    }
    $assetsProperty = $Release.PSObject.Properties['assets']
    if ($assetsProperty.Value -isnot [array]) {
        throw "$Context assets must be an array; refusing to modify the release."
    }
    $assetNames = [Collections.Generic.List[string]]::new()
    foreach ($asset in $assetsProperty.Value) {
        if ($null -eq $asset -or $asset -isnot [pscustomobject]) {
            throw "$Context contains an asset without a valid name; refusing to modify the release."
        }
        $assetNameProperty = $asset.PSObject.Properties['name']
        if ($null -eq $assetNameProperty -or $assetNameProperty.Value -isnot [string] -or [string]::IsNullOrEmpty($assetNameProperty.Value)) {
            throw "$Context contains an asset without a valid name; refusing to modify the release."
        }
        $assetNames.Add($assetNameProperty.Value)
    }
    [pscustomobject]@{
        Id = [long]$idProperty.Value
        Tag = $tagProperty.Value
        IsDraft = [bool]$draftProperty.Value
        IsPrerelease = [bool]$prereleaseProperty.Value
        Name = $nameProperty.Value
        Body = $bodyProperty.Value
        AssetNames = [string[]]$assetNames.ToArray()
    }
}

function Get-ReleaseByLiteralTag {
    # REST by tag exposes published releases. GraphQL by literal tag exposes a
    # draft reference; its full metadata is then read from REST by release id.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][ValidateScript({ $_.PSTypeNames -ccontains 'CustomSettings.ReleaseRepository' })][pscustomobject]$Repository,
        [Parameter(Mandatory)][scriptblock]$GhInvoker
    )
    $repositoryParts = $Repository
    $encodedTag = [Uri]::EscapeDataString($Tag)
    $publishedResponse = & $GhInvoker @(
        'api', '--include', '--method', 'GET',
        "repos/$($repositoryParts.FullName)/releases/tags/$encodedTag"
    )
    if ($null -eq $publishedResponse) {
        throw 'gh invoker returned no result for the published release lookup.'
    }
    $publishedLookup = ConvertFrom-GhIncludedResponse -StandardOutput ([string]$publishedResponse.StdOut) -ExitCode ([int]$publishedResponse.ExitCode) -Context 'REST tag lookup'
    if ($publishedLookup.Exists) {
        $published = ConvertTo-ReleaseSnapshot -Release $publishedLookup.Release -ExpectedTag $Tag -Context 'REST tag lookup'
        if ($published.IsDraft) {
            throw "REST tag lookup for literal tag '$Tag' unexpectedly returned a draft; only published releases are trusted there, so refusing to modify it."
        }
        return [pscustomobject]@{ Exists = $true; Source = 'Published'; Release = $published }
    }

    $query = 'query RepositoryReleaseByTag($owner: String!, $name: String!, $tagName: String!) { repository(owner: $owner, name: $name) { release(tagName: $tagName) { databaseId isDraft } } }'
    $referenceResponse = & $GhInvoker @(
        'api', 'graphql', '--method', 'POST',
        '-f', "query=$query",
        '-f', "owner=$($repositoryParts.Owner)",
        '-f', "name=$($repositoryParts.Name)",
        '-f', "tagName=$Tag"
    )
    if ($null -eq $referenceResponse) {
        throw 'gh invoker returned no result for the GraphQL draft lookup.'
    }
    $draftReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput ([string]$referenceResponse.StdOut) -ExitCode ([int]$referenceResponse.ExitCode)
    if (-not $draftReference.Exists) {
        return [pscustomobject]@{ Exists = $false; Source = 'None'; Release = $null }
    }
    if (-not $draftReference.IsDraft) {
        throw "GraphQL found a non-draft release for literal tag '$Tag' although REST found no published release; refusing to modify it."
    }

    $detailsResponse = & $GhInvoker @(
        'api', '--include', '--method', 'GET',
        "repos/$($repositoryParts.FullName)/releases/$($draftReference.DatabaseId)"
    )
    if ($null -eq $detailsResponse) {
        throw 'gh invoker returned no result for the draft details lookup.'
    }
    $detailsLookup = ConvertFrom-GhIncludedResponse -StandardOutput ([string]$detailsResponse.StdOut) -ExitCode ([int]$detailsResponse.ExitCode) -Context 'Draft details lookup'
    if (-not $detailsLookup.Exists) {
        throw "Draft details for literal tag '$Tag' were not found; refusing to guess or create a replacement."
    }
    $draft = ConvertTo-ReleaseSnapshot -Release $detailsLookup.Release -ExpectedTag $Tag -Context 'Draft details lookup'
    if (-not $draft.IsDraft) {
        throw "Draft details lookup for literal tag '$Tag' is not a draft; it contradicts the GraphQL reference, so refusing to modify it."
    }
    if ($draft.Id -ne $draftReference.DatabaseId) {
        throw "Draft details id $($draft.Id) does not match GraphQL databaseId $($draftReference.DatabaseId); refusing to modify another release."
    }
    [pscustomobject]@{ Exists = $true; Source = 'Draft'; Release = $draft }
}

function Get-UnexpectedAssetName {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$AssetNames,
        [Parameter(Mandatory)][string]$ZipName
    )
    return @($AssetNames | Where-Object { $_ -cne $ZipName } | Sort-Object -CaseSensitive)
}

function Assert-PreservedDraftState {
    param(
        [Parameter(Mandatory)]$Expected,
        [Parameter(Mandatory)]$Actual,
        [Parameter(Mandatory)][string]$ZipName,
        [Parameter(Mandatory)][string]$Stage
    )
    if ($Actual.Id -ne $Expected.Id -or $Actual.Tag -cne $Expected.Tag -or -not $Actual.IsDraft) {
        throw "$Stage did not confirm the same literal-tag draft; nothing was published or deleted automatically. Inspect the retained draft."
    }
    if ($Actual.Name -cne $Expected.Name) {
        throw "$Stage found that the existing draft title changed; it was not edited or repaired automatically. Inspect the retained draft."
    }
    if (-not [string]::Equals([string]$Actual.Body, [string]$Expected.Body, [StringComparison]::Ordinal)) {
        throw "$Stage found that the existing draft notes changed; they were not edited or repaired automatically. Inspect the retained draft."
    }
    if ($Actual.IsPrerelease -ne $Expected.IsPrerelease) {
        throw "$Stage found that the existing draft prerelease choice changed; it was not edited or repaired automatically. Inspect the retained draft."
    }
    $expectedUnexpected = @(Get-UnexpectedAssetName -AssetNames $Expected.AssetNames -ZipName $ZipName)
    $actualUnexpected = @(Get-UnexpectedAssetName -AssetNames $Actual.AssetNames -ZipName $ZipName)
    if (($expectedUnexpected -join "`n") -cne ($actualUnexpected -join "`n")) {
        throw "$Stage found that unexpected assets changed; nothing was deleted or repaired automatically. Inspect the retained draft."
    }
    if (@($Actual.AssetNames | Where-Object { $_ -ceq $ZipName }).Count -gt 1) {
        throw "$Stage reports more than one '$ZipName' asset; refusing to guess which one to replace."
    }
}

function Assert-GhMutationSucceeded {
    param(
        [Parameter(Mandatory)][AllowNull()]$Response,
        [Parameter(Mandatory)][string]$Action,
        [Parameter(Mandatory)][string]$RetentionMessage
    )
    if ($null -eq $Response -or $Response.ExitCode -ne 0) {
        $exitCode = if ($null -eq $Response) { '<no result>' } else { $Response.ExitCode }
        $detail = if ($null -eq $Response) { '' } else { ([string]$Response.StdErr).Trim() }
        throw "$Action failed with exit code $exitCode. $RetentionMessage gh: $detail"
    }
}

function Update-DraftRelease {
    <#
    .SYNOPSIS
    Creates a fresh draft or replaces only the expected ZIP on a literal-tag
    draft. It never edits draft metadata, publishes, deletes, or clears flags.

    .DESCRIPTION
    --clobber is not atomic. State is re-read immediately before upload; a
    concurrently published or changed draft fails that recheck. GitHub offers
    no conditional asset-replacement operation, so a publication racing after
    the last recheck and during upload cannot be excluded by this workflow.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$Title,
        [string]$Notes = 'Draft release for tag.',
        [scriptblock]$GhInvoker
    )
    $repositoryParts = ConvertTo-ReleaseRepository -Repository $Repository
    $fullZipPath = [IO.Path]::GetFullPath($ZipPath)
    $zipName = [IO.Path]::GetFileName($fullZipPath)
    if ($zipName -cne 'CustomSettings.zip') {
        throw "The only supported release asset is CustomSettings.zip; refusing '$fullZipPath'."
    }
    if (-not [IO.File]::Exists($fullZipPath)) {
        throw "The fresh $zipName was not found at $fullZipPath."
    }
    if ((Get-Item -LiteralPath $fullZipPath).Length -le 0) {
        throw "The fresh $zipName at $fullZipPath is empty."
    }
    if ([string]::IsNullOrWhiteSpace($Title)) {
        throw 'A release title is required.'
    }
    if (-not $PSBoundParameters.ContainsKey('GhInvoker')) {
        $GhInvoker = {
            param([string[]]$Arguments)
            Invoke-NativeProcess -FilePath 'gh' -Arguments $Arguments
        }
    }

    $lookup = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts -GhInvoker $GhInvoker
    if ($lookup.Exists -and -not $lookup.Release.IsDraft) {
        throw "Release for literal tag '$Tag' is published; refusing to modify its title, notes, flags, or assets."
    }

    if (-not $lookup.Exists) {
        Write-Host "No release exists for literal tag '$Tag'. Creating a draft named '$Title' with only $zipName; no prerelease flag is set."
        $createArguments = @(
            'release', 'create', '--repo', $repositoryParts.FullName, '--draft', '--verify-tag',
            '--title', $Title, '--notes', $Notes, $Tag, $fullZipPath
        )
        $createResult = & $GhInvoker $createArguments
        Assert-GhMutationSucceeded -Response $createResult -Action 'gh release create' -RetentionMessage 'A draft may have been created and may be incomplete; it is retained for inspection. No automatic cleanup, publication, or flag change was attempted.'

        try {
            $readBack = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts -GhInvoker $GhInvoker
        } catch {
            throw "Draft read-back failed after create: $($_.Exception.Message) Any created draft is retained; no automatic cleanup or publication was attempted."
        }
        if (-not $readBack.Exists -or -not $readBack.Release.IsDraft) {
            throw "Read-back after create did not confirm a draft for '$Tag'. Any created draft is retained; nothing was deleted, edited, or published automatically."
        }
        $created = $readBack.Release
        if ($created.Tag -cne $Tag -or $created.Name -cne $Title) {
            throw 'Read-back after create did not confirm the literal tag and requested title. The retained draft was not edited automatically.'
        }
        if (-not [string]::Equals([string]$created.Body, $Notes, [StringComparison]::Ordinal)) {
            throw 'Read-back after create did not confirm the requested notes. The retained draft was not edited automatically.'
        }
        if ($created.IsPrerelease) {
            throw 'Read-back after create found a prerelease flag that this workflow did not set. The retained draft was not edited or published automatically.'
        }
        $unexpected = @(Get-UnexpectedAssetName -AssetNames $created.AssetNames -ZipName $zipName)
        if ($unexpected.Count -ne 0) {
            throw "Read-back after create found unexpected assets: $($unexpected -join ', '). They were retained, not deleted; inspect the draft."
        }
        if (@($created.AssetNames | Where-Object { $_ -ceq $zipName }).Count -ne 1) {
            throw "Read-back after create did not confirm exactly one fresh $zipName. The retained draft was not edited, cleaned up, or published."
        }
        return [pscustomobject]@{
            Action = 'CreatedDraft'
            Tag = $Tag
            Title = $Title
            Notes = $Notes
            ExistingAsset = $false
            UnexpectedAssets = @()
        }
    }

    $before = $lookup.Release
    $unexpectedBefore = @(Get-UnexpectedAssetName -AssetNames $before.AssetNames -ZipName $zipName)
    if ($unexpectedBefore.Count -ne 0) {
        Write-Warning "Existing draft for tag '$Tag' contains unexpected assets that will be left untouched and are never deleted: $($unexpectedBefore -join ', '). Only the expected asset '$zipName' will be replaced."
    }
    $caseVariants = @($before.AssetNames | Where-Object { $_ -cne $zipName -and $_ -ieq $zipName })
    if ($caseVariants.Count -ne 0) {
        throw "Existing draft has an unexpected case variant '$($caseVariants[0])' of the expected asset. It is left untouched; refusing a replacement that might resolve the wrong asset name."
    }
    if (@($before.AssetNames | Where-Object { $_ -ceq $zipName }).Count -gt 1) {
        throw "Existing draft reports more than one '$zipName' asset; refusing to guess which one to replace."
    }
    Write-Host "Reusing existing draft for literal tag '$Tag'. Its title, notes, prerelease choice, and other assets will not be modified. gh --clobber replacement is non-atomic; the draft is retained on failure."

    # The last read happens immediately before the modifying command. If the
    # draft was published or its preserved state changed, fail without upload.
    $currentLookup = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts -GhInvoker $GhInvoker
    if (-not $currentLookup.Exists) {
        throw "Existing draft for '$Tag' disappeared before upload; refusing to create or modify a release in this state."
    }
    Assert-PreservedDraftState -Expected $before -Actual $currentLookup.Release -ZipName $zipName -Stage 'Read immediately before upload'

    $uploadArguments = @(
        'release', 'upload', '--clobber', '--repo', $repositoryParts.FullName, $Tag, $fullZipPath
    )
    $uploadResult = & $GhInvoker $uploadArguments
    Assert-GhMutationSucceeded -Response $uploadResult -Action 'gh release upload --clobber' -RetentionMessage 'Replacement is not atomic: the previous asset may already be removed or the replacement may be missing or incomplete. The draft is retained for inspection; no automatic cleanup, publication, or flag change was attempted.'

    try {
        $readBack = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts -GhInvoker $GhInvoker
    } catch {
        throw "Draft read-back failed after upload: $($_.Exception.Message) The draft is retained for inspection; no automatic cleanup or publication was attempted."
    }
    if (-not $readBack.Exists) {
        throw "Read-back after upload did not find the release for '$Tag'. The draft, if present, is retained; no cleanup was attempted."
    }
    Assert-PreservedDraftState -Expected $before -Actual $readBack.Release -ZipName $zipName -Stage 'Read-back after upload'
    if (@($readBack.Release.AssetNames | Where-Object { $_ -ceq $zipName }).Count -ne 1) {
        throw "Read-back after upload did not confirm exactly one $zipName. The draft is retained for inspection and was not cleaned up or published."
    }
    [pscustomobject]@{
        Action = 'UpdatedDraft'
        Tag = $Tag
        Title = [string]$before.Name
        Notes = [string]$before.Body
        ExistingAsset = @($before.AssetNames | Where-Object { $_ -ceq $zipName }).Count -eq 1
        Prerelease = $before.IsPrerelease
        UnexpectedAssets = @($unexpectedBefore)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $releaseTag = $env:GITHUB_REF_NAME
    $releaseVersion = $env:VERSION
    $modTitle = $env:MOD_TITLE
    $repositoryName = $env:GITHUB_REPOSITORY
    $releaseZip = $env:ZIP_PATH
    if ([string]::IsNullOrWhiteSpace($releaseTag) -or [string]::IsNullOrWhiteSpace($releaseVersion) -or
        [string]::IsNullOrWhiteSpace($modTitle) -or [string]::IsNullOrWhiteSpace($repositoryName) -or
        [string]::IsNullOrWhiteSpace($releaseZip)) {
        throw 'GITHUB_REF_NAME, VERSION, MOD_TITLE, GITHUB_REPOSITORY, and ZIP_PATH are required.'
    }
    if ($releaseVersion -cnotmatch '\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z') {
        throw "VERSION '$releaseVersion' is not a valid ASCII SemVer 2.0.0 core with optional prerelease/build metadata."
    }
    Update-DraftRelease -Tag $releaseTag -Repository $repositoryName -ZipPath $releaseZip -Title "$modTitle $releaseVersion"
}
