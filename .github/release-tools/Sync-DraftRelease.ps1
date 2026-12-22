Set-StrictMode -Version Latest

function ConvertFrom-GhIncludedResponse {
    <#
    .SYNOPSIS
    Interprets `gh api --include` output. Only HTTP 200 (with gh exit 0) is a
    release and only HTTP 404 (with nonzero gh exit) is confirmed absence.
    Authentication, transport, server, or output-shape errors never mean absent.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$StandardOutput,

        [Parameter(Mandatory)]
        [int]$ExitCode
    )

    $statusMatch = [regex]::Match(
        $StandardOutput,
        '\AHTTP/\S+\s+(?<status>[0-9]{3})[^\r\n]*\r?\n(?<rest>[\s\S]*)\z'
    )
    if (-not $statusMatch.Success) {
        throw 'gh api did not return parseable HTTP status and headers; refusing to guess whether a release exists.'
    }
    $status = [int]$statusMatch.Groups['status'].Value
    $rest = $statusMatch.Groups['rest'].Value
    $separator = [regex]::Match($rest, '\r?\n\r?\n')
    if (-not $separator.Success) {
        throw 'gh api returned HTTP status line but no complete header terminator.'
    }
    $body = $rest.Substring($separator.Index + $separator.Length)

    if ($status -eq 404 -and $ExitCode -ne 0) {
        return [pscustomobject]@{ Status = $status; Exists = $false; Release = $null }
    }
    if ($status -ne 200 -or $ExitCode -ne 0) {
        throw "gh api failed with exit code $ExitCode and HTTP status $status."
    }
    try {
        $release = ConvertFrom-Json -InputObject $body -ErrorAction Stop
    } catch {
        throw "gh api returned HTTP 200 but its JSON body could not be parsed: $($_.Exception.Message)"
    }
    if ($null -eq $release -or $release -isnot [pscustomobject]) {
        throw 'gh api returned HTTP 200 but not a single release JSON object.'
    }
    [pscustomobject]@{ Status = $status; Exists = $true; Release = $release }
}

function ConvertFrom-GhDraftReferenceResponse {
    <#
    .SYNOPSIS
    Interprets gh's GraphQL draft reference for a literal tag.

    .DESCRIPTION
    REST repos/{owner}/{repo}/releases/tags/{tag} only returns published
    releases. As in gh v2.97.0's FetchRelease, a draft is found with
    repository.release(tagName:), then read in full from the REST release-by-id
    endpoint. Only a successful, well-formed response with an explicit null
    release means "no draft reference". Transport, authentication, GraphQL
    errors, and malformed output fail closed.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$StandardOutput,

        [Parameter(Mandatory)]
        [int]$ExitCode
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
        throw "GitHub GraphQL draft lookup returned output that could not be parsed as JSON: $($_.Exception.Message)"
    }
    if ($null -eq $document -or $document -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup did not return a single GraphQL JSON object.'
    }
    $errorsProperty = $document.PSObject.Properties['errors']
    if ($null -ne $errorsProperty -and $null -ne $errorsProperty.Value) {
        throw 'GitHub GraphQL draft lookup returned one or more errors; refusing to guess whether a release exists.'
    }

    $dataProperty = $document.PSObject.Properties['data']
    if ($null -eq $dataProperty -or $dataProperty.Value -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup response is missing an object data property.'
    }
    $repositoryProperty = $dataProperty.Value.PSObject.Properties['repository']
    if ($null -eq $repositoryProperty -or $repositoryProperty.Value -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup response is missing an object repository property.'
    }
    $releaseProperty = $repositoryProperty.Value.PSObject.Properties['release']
    if ($null -eq $releaseProperty) {
        throw 'GitHub GraphQL draft lookup response is missing the release property.'
    }
    $release = $releaseProperty.Value
    if ($null -eq $release) {
        return [pscustomobject]@{ Exists = $false; DatabaseId = $null; IsDraft = $false }
    }
    if ($release -isnot [pscustomobject]) {
        throw 'GitHub GraphQL draft lookup release property must be null or an object.'
    }

    $idProperty = $release.PSObject.Properties['databaseId']
    if ($null -eq $idProperty) {
        throw 'GitHub GraphQL draft lookup response is missing databaseId.'
    }
    $idValue = $idProperty.Value
    if (-not (($idValue -is [int] -or $idValue -is [long]) -and $idValue -gt 0)) {
        throw 'GitHub GraphQL draft lookup databaseId must be a positive integer.'
    }
    $draftProperty = $release.PSObject.Properties['isDraft']
    if ($null -eq $draftProperty -or $draftProperty.Value -isnot [bool]) {
        throw 'GitHub GraphQL draft lookup response is missing a boolean isDraft.'
    }
    [pscustomobject]@{
        Exists = $true
        DatabaseId = [long]$idValue
        IsDraft = [bool]$draftProperty.Value
    }
}

function ConvertTo-ReleaseRepository {
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Repository
    )
    if ($Repository -cnotmatch '\A[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?/[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?\z') {
        throw "Repository must be an explicit owner/name pair, not '$Repository'."
    }
    $parts = $Repository.Split('/')
    [pscustomobject]@{ FullName = $Repository; Owner = $parts[0]; Name = $parts[1] }
}

function ConvertTo-ReleaseSnapshot {
    <#
    .SYNOPSIS
    Normalizes a full REST release object into one validated draft-relevant
    shape. Raw nullable title/notes and all asset names are preserved so that
    read-back comparisons use one unambiguous representation.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        $Release,

        [Parameter(Mandatory)]
        [string]$ExpectedTag,

        [Parameter(Mandatory)]
        [string]$Context
    )
    if ($null -eq $Release -or $Release -isnot [pscustomobject]) {
        throw "$Context response is not a single release object; refusing to modify it."
    }
    $idProperty = $Release.PSObject.Properties['id']
    if ($null -eq $idProperty -or -not (($idProperty.Value -is [int] -or $idProperty.Value -is [long]) -and $idProperty.Value -gt 0)) {
        throw "$Context response has no unambiguous positive integer id; refusing to modify it."
    }
    $tagProperty = $Release.PSObject.Properties['tag_name']
    if ($null -eq $tagProperty -or $tagProperty.Value -isnot [string] -or $tagProperty.Value -cne $ExpectedTag) {
        $actualTag = if ($null -eq $tagProperty) { '<missing>' } else { [string]$tagProperty.Value }
        throw "Release lookup returned tag '$actualTag' instead of literal '$ExpectedTag'; refusing to modify it."
    }
    $draftProperty = $Release.PSObject.Properties['draft']
    if ($null -eq $draftProperty -or $draftProperty.Value -isnot [bool]) {
        throw "$Context has no unambiguous draft flag; refusing to modify it."
    }
    foreach ($propertyName in @('name', 'body', 'assets')) {
        if ($null -eq $Release.PSObject.Properties[$propertyName]) {
            throw "$Context response is missing '$propertyName'; refusing to modify a release whose state cannot be verified."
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
        throw "$Context has ambiguous notes; refusing to modify it."
    }
    $assetsProperty = $Release.PSObject.Properties['assets']
    if ($assetsProperty.Value -isnot [array]) {
        throw "$Context assets must be an array; refusing to modify it."
    }
    $assetNames = [Collections.Generic.List[string]]::new()
    foreach ($asset in $assetsProperty.Value) {
        if ($null -eq $asset -or $asset -isnot [pscustomobject]) {
            throw "$Context contains an asset without a valid name; refusing to modify it."
        }
        $assetNameProperty = $asset.PSObject.Properties['name']
        if ($null -eq $assetNameProperty -or $assetNameProperty.Value -isnot [string] -or [string]::IsNullOrEmpty($assetNameProperty.Value)) {
            throw "$Context contains an asset without a valid name; refusing to modify it."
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

function Get-DraftReleaseReference {
    <#
    .SYNOPSIS
    Uses gh's GraphQL API to find a draft release by literal tag name.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Tag,

        [Parameter(Mandatory)]
        [string]$Repository,

        [Parameter(Mandatory)]
        [scriptblock]$GhInvoker
    )
    $repositoryParts = ConvertTo-ReleaseRepository -Repository $Repository
    $query = 'query RepositoryReleaseByTag($owner: String!, $name: String!, $tagName: String!) { repository(owner: $owner, name: $name) { release(tagName: $tagName) { databaseId isDraft } } }'
    $ghArguments = @(
        'api', 'graphql', '--method', 'POST',
        '-f', "query=$query",
        '-f', "owner=$($repositoryParts.Owner)",
        '-f', "name=$($repositoryParts.Name)",
        '-f', "tagName=$Tag"
    )
    $response = & $GhInvoker $ghArguments
    if ($null -eq $response) {
        throw 'gh invoker returned no result for the GraphQL draft lookup.'
    }
    ConvertFrom-GhDraftReferenceResponse -StandardOutput ([string]$response.StdOut) -ExitCode ([int]$response.ExitCode)
}

function Get-ReleaseByLiteralTag {
    <#
    .SYNOPSIS
    Looks up the literal tag across both GitHub release views without modifying
    anything: published via REST by tag, draft via GraphQL plus REST by id.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Tag,
        [Parameter(Mandatory)]
        [string]$Repository,
        [Parameter(Mandatory)]
        [scriptblock]$GhInvoker
    )
    $repositoryParts = ConvertTo-ReleaseRepository -Repository $Repository
    $encodedTag = [Uri]::EscapeDataString($Tag)
    $publishedResponse = & $GhInvoker @(
        'api', '--include', '--method', 'GET',
        "repos/$($repositoryParts.FullName)/releases/tags/$encodedTag"
    )
    if ($null -eq $publishedResponse) {
        throw 'gh invoker returned no result for the published release lookup.'
    }
    $publishedLookup = ConvertFrom-GhIncludedResponse -StandardOutput ([string]$publishedResponse.StdOut) -ExitCode ([int]$publishedResponse.ExitCode)
    if ($publishedLookup.Exists) {
        $published = ConvertTo-ReleaseSnapshot -Release $publishedLookup.Release -ExpectedTag $Tag -Context 'REST tag lookup'
        if ($published.IsDraft) {
            throw "REST tag lookup for literal tag '$Tag' unexpectedly returned a draft; only published releases are trusted from that endpoint, so refusing to modify it."
        }
        return [pscustomobject]@{ Exists = $true; Source = 'Published'; Release = $published }
    }

    $draftReference = Get-DraftReleaseReference -Tag $Tag -Repository $repositoryParts.FullName -GhInvoker $GhInvoker
    if (-not $draftReference.Exists) {
        return [pscustomobject]@{ Exists = $false; Source = 'None'; Release = $null }
    }
    if (-not $draftReference.IsDraft) {
        throw "GitHub GraphQL found a non-draft release for literal tag '$Tag' although REST tag lookup found no published release; refusing to modify it."
    }

    $detailsResponse = & $GhInvoker @(
        'api', '--include', '--method', 'GET',
        "repos/$($repositoryParts.FullName)/releases/$($draftReference.DatabaseId)"
    )
    if ($null -eq $detailsResponse) {
        throw 'gh invoker returned no result for the draft details lookup.'
    }
    $detailsLookup = ConvertFrom-GhIncludedResponse -StandardOutput ([string]$detailsResponse.StdOut) -ExitCode ([int]$detailsResponse.ExitCode)
    if (-not $detailsLookup.Exists) {
        throw "Draft details for literal tag '$Tag' (databaseId $($draftReference.DatabaseId)) were not found; refusing to guess or create a replacement."
    }
    $draft = ConvertTo-ReleaseSnapshot -Release $detailsLookup.Release -ExpectedTag $Tag -Context 'Draft details lookup'
    if (-not $draft.IsDraft) {
        throw "Draft details lookup for literal tag '$Tag' is not a draft; it contradicts the GraphQL draft reference, so refusing to modify it."
    }
    if ($draft.Id -ne $draftReference.DatabaseId) {
        throw "Draft details id $($draft.Id) does not match GraphQL databaseId $($draftReference.DatabaseId); refusing to modify a different release."
    }
    [pscustomobject]@{ Exists = $true; Source = 'Draft'; Release = $draft }
}

function Sync-DraftRelease {
    <#
    .SYNOPSIS
    Creates or carefully reuses a GitHub draft for an already validated and
    freshly built release. This function never publishes or deletes anything.

    .DESCRIPTION
    The literal tag is looked up first in both release views. REST by tag finds
    published releases; GraphQL by tag finds drafts, whose full details are
    read by id. A published release fails before any modification. A new release
    is created with --draft, --verify-tag, a blank body, and the fresh
    CustomSettings.zip. An existing draft is never edited: only its expected ZIP
    is passed to `gh release upload --clobber`. Title, notes, prerelease choice,
    and unexpected assets are left alone; unexpected assets are named in a
    warning. gh documents --clobber as non-atomic, so a failed upload can leave
    the draft incomplete or missing the expected asset. Such failures are
    raised, the draft is retained, and no cleanup is attempted.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Tag,

        [Parameter(Mandatory)]
        [string]$ProjectFile,

        [Parameter(Mandatory)]
        [string]$ZipPath,

        [Parameter(Mandatory)]
        [string]$Repository,

        [scriptblock]$GhInvoker
    )

    # These checks all precede the first gh invocation.
    $metadata = Resolve-ReleaseMetadata -Tag $Tag -ProjectFile $ProjectFile
    $repositoryParts = ConvertTo-ReleaseRepository -Repository $Repository
    $fullZipPath = [IO.Path]::GetFullPath($ZipPath)
    $zipName = 'CustomSettings.zip'
    if ([IO.Path]::GetFileName($fullZipPath) -cne $zipName) {
        throw "The only supported release asset is $zipName; refusing '$fullZipPath'."
    }
    if (-not [IO.File]::Exists($fullZipPath)) {
        throw "The fresh $zipName was not found at $fullZipPath."
    }
    if ((Get-Item -LiteralPath $fullZipPath).Length -le 0) {
        throw "The fresh $zipName at $fullZipPath is empty."
    }

    if (-not $PSBoundParameters.ContainsKey('GhInvoker')) {
        $GhInvoker = {
            param([string[]]$Arguments)
            Invoke-NativeProcess -FilePath 'gh' -Arguments $Arguments
        }
    }

    $lookup = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts.FullName -GhInvoker $GhInvoker
    if ($lookup.Exists -and -not $lookup.Release.IsDraft) {
        throw "Release for literal tag '$Tag' is published; refusing to modify its title or assets."
    }

    if (-not $lookup.Exists) {
        Write-Host "No release exists for literal tag '$Tag'. Creating a draft named '$($metadata.ReleaseTitle)'."
        $createArguments = @(
            'release', 'create', '--repo', $repositoryParts.FullName, '--draft', '--verify-tag',
            '--title', $metadata.ReleaseTitle, '--notes', '', $Tag, $fullZipPath
        )
        $createResult = & $GhInvoker $createArguments
        if ($null -eq $createResult -or $createResult.ExitCode -ne 0) {
            $exitCode = if ($null -eq $createResult) { '<no result>' } else { $createResult.ExitCode }
            $detail = if ($null -eq $createResult) { '' } else { ([string]$createResult.StdErr).Trim() }
            throw "gh release create failed with exit code $exitCode. A draft may have been created and may be incomplete; it is retained for inspection. No automatic cleanup or publication was attempted. gh: $detail"
        }

        try {
            $readBack = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts.FullName -GhInvoker $GhInvoker
        } catch {
            throw "Draft read-back failed after create reported success: $($_.Exception.Message) Any draft that was created is retained for inspection; no automatic cleanup or publication was attempted."
        }
        if (-not $readBack.Exists) {
            throw "Draft read-back did not find the release for '$Tag' after create reported success. Any draft that was created is retained for inspection; no cleanup was attempted."
        }
        $draft = $readBack.Release
        if ($draft.Tag -cne $Tag -or -not $draft.IsDraft) {
            throw "Draft read-back for '$Tag' did not confirm a draft with the literal tag; nothing was edited, deleted, or published automatically."
        }
        if ($draft.Name -cne $metadata.ReleaseTitle) {
            throw "Draft read-back title '$($draft.Name)' did not match requested '$($metadata.ReleaseTitle)'; it was not edited automatically. Inspect the retained draft."
        }
        if ($draft.IsPrerelease) {
            throw 'New draft read-back did not confirm the default non-prerelease state; the draft was not edited or published automatically. Inspect the retained draft.'
        }
        if (-not [string]::Equals([string]$draft.Body, '', [StringComparison]::Ordinal)) {
            throw 'New draft read-back did not confirm blank notes; the draft was not edited or published automatically. Inspect the retained draft.'
        }
        $unexpectedAfterCreate = @($draft.AssetNames | Where-Object { $_ -cne $zipName })
        if ($unexpectedAfterCreate.Count -ne 0) {
            throw "Draft read-back found unexpected assets: $($unexpectedAfterCreate -join ', '). They were not deleted and are retained for inspection; no cleanup was attempted."
        }
        $expectedAfterCreate = @($draft.AssetNames | Where-Object { $_ -ceq $zipName })
        if ($expectedAfterCreate.Count -ne 1) {
            throw "Draft read-back did not confirm exactly one fresh $zipName (found $($expectedAfterCreate.Count)); no asset was deleted or repaired automatically. Inspect the retained draft."
        }
        return [pscustomobject]@{
            Action = 'CreatedDraft'
            Tag = $Tag
            Version = $metadata.Version
            ReleaseTitle = $metadata.ReleaseTitle
            ZipPath = $fullZipPath
            ExistingTitle = [string]$draft.Name
            UnexpectedAssets = @()
        }
    }

    $before = $lookup.Release
    # Everything we promise to preserve was validated while normalizing the draft.
    $beforeNames = @($before.AssetNames)
    $unexpectedBefore = @($beforeNames | Where-Object { $_ -cne $zipName } | Sort-Object)
    $unexpectedBeforeText = if ($unexpectedBefore.Count -eq 0) { '<none>' } else { $unexpectedBefore -join ', ' }
    if ($unexpectedBefore.Count -gt 0) {
        Write-Warning "Existing draft for tag '$Tag' contains unexpected assets that will be left untouched and are never deleted: $($unexpectedBefore -join ', '). Only the expected asset '$zipName' will be replaced."
    }
    $caseVariants = @($beforeNames | Where-Object { $_ -cne $zipName -and $_ -ieq $zipName })
    if ($caseVariants.Count -gt 0) {
        throw "Existing draft has an unexpected case variant '$($caseVariants[0])' of the expected asset. It is left untouched; refusing a replacement that might resolve the wrong asset name."
    }
    if (@($beforeNames | Where-Object { $_ -ceq $zipName }).Count -gt 1) {
        throw "Existing draft reports more than one '$zipName' asset; refusing to guess which one to replace."
    }
    Write-Host "Reusing existing draft for literal tag '$Tag'. Its title, notes, prerelease choice, and other assets are not modified."

    $uploadArguments = @(
        'release', 'upload', '--clobber', '--repo', $repositoryParts.FullName, $Tag, $fullZipPath
    )
    $uploadResult = & $GhInvoker $uploadArguments
    if ($null -eq $uploadResult -or $uploadResult.ExitCode -ne 0) {
        $exitCode = if ($null -eq $uploadResult) { '<no result>' } else { $uploadResult.ExitCode }
        $detail = if ($null -eq $uploadResult) { '' } else { ([string]$uploadResult.StdErr).Trim() }
        throw "gh release upload --clobber failed with exit code $exitCode. Replacement is not atomic: the previous '$zipName' may already have been removed or the replacement may be missing or incomplete. The draft is retained for inspection; no automatic cleanup or publication was attempted. gh: $detail"
    }

    try {
        $readBack = Get-ReleaseByLiteralTag -Tag $Tag -Repository $repositoryParts.FullName -GhInvoker $GhInvoker
    } catch {
        throw "Draft read-back failed after upload reported success: $($_.Exception.Message) The draft is retained for inspection; no automatic cleanup or publication was attempted."
    }
    if (-not $readBack.Exists) {
        throw "Draft read-back did not find the release for '$Tag' after upload reported success. The draft, if present, is retained for inspection; no cleanup was attempted."
    }
    $after = $readBack.Release
    if ($after.Tag -cne $Tag -or -not $after.IsDraft) {
        throw "Draft read-back for '$Tag' did not confirm a draft with the literal tag; nothing was edited, deleted, or published automatically."
    }
    if ($after.Name -cne $before.Name) {
        throw "Existing draft title changed unexpectedly during reuse; it was not edited or repaired automatically. Inspect the retained draft."
    }
    if (-not [string]::Equals([string]$after.Body, [string]$before.Body, [StringComparison]::Ordinal)) {
        throw 'Existing draft notes changed unexpectedly during reuse; they were not edited or repaired automatically. Inspect the retained draft.'
    }
    if ($after.IsPrerelease -ne $before.IsPrerelease) {
        throw 'Existing draft prerelease choice changed unexpectedly during reuse; it was not edited or repaired automatically. Inspect the retained draft.'
    }
    $unexpectedAfter = @($after.AssetNames | Where-Object { $_ -cne $zipName } | Sort-Object)
    if (($unexpectedBefore -join "`n") -cne ($unexpectedAfter -join "`n")) {
        $unexpectedAfterText = if ($unexpectedAfter.Count -eq 0) { '<none>' } else { $unexpectedAfter -join ', ' }
        throw "Unexpected assets on the existing draft changed during reuse (before: $unexpectedBeforeText; after: $unexpectedAfterText); nothing was deleted or repaired automatically. Inspect the retained draft."
    }
    $expectedAfter = @($after.AssetNames | Where-Object { $_ -ceq $zipName })
    if ($expectedAfter.Count -ne 1) {
        $expectedAfterText = if ($expectedAfter.Count -eq 0) { '<none>' } else { $expectedAfter -join ', ' }
        throw "Draft read-back did not confirm exactly one $zipName after upload (found: $expectedAfterText); the draft is retained for inspection and was not cleaned up or published."
    }

    [pscustomobject]@{
        Action = 'UpdatedDraft'
        Tag = $Tag
        Version = $metadata.Version
        ReleaseTitle = $metadata.ReleaseTitle
        ExistingTitle = [string]$before.Name
        PreservedPrerelease = [bool]$before.IsPrerelease
        ZipPath = $fullZipPath
        ExistingExpectedAsset = ($beforeNames -ccontains $zipName)
        UnexpectedAssets = @($unexpectedBefore)
    }
}
