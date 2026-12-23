#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
. (Join-Path $repositoryRoot '.github/release-tools/Update-DraftRelease.ps1')

$script:fake = $null
$script:FakeInvoker = {
    param([string[]]$Arguments)
    [void]$script:fake.Calls.Add([string[]]$Arguments)
    if ($script:fake.Responses.Count -eq 0) { throw "Unexpected fake gh call: $($Arguments -join ' ')" }
    return $script:fake.Responses.Dequeue()
}

function New-FakeGh {
    param([object[]]$Responses = @())
    $state = [pscustomobject]@{
        Responses = [Collections.Generic.Queue[object]]::new()
        Calls = [Collections.Generic.List[object]]::new()
    }
    foreach ($response in $Responses) { $state.Responses.Enqueue($response) }
    $script:fake = $state
    return $state
}

function New-NativeResult {
    param([int]$ExitCode = 0, [string]$StdOut = '', [string]$StdErr = '')
    [pscustomobject]@{ ExitCode = $ExitCode; StdOut = $StdOut; StdErr = $StdErr }
}

function New-IncludedResponse {
    param([int]$Status, [int]$ExitCode, [string]$Body)
    $reason = if ($Status -eq 200) { 'OK' } elseif ($Status -eq 404) { 'Not Found' } else { 'Other' }
    New-NativeResult -ExitCode $ExitCode -StdOut "HTTP/2.0 $Status $reason`r`nContent-Type: application/json`r`nX-Test: kept`r`n`r`n$Body"
}

function New-ReleasePayload {
    param(
        [long]$Id = 42,
        [string]$Tag = 'v2.0.0-rc.1+build.5',
        [bool]$Draft = $true,
        [bool]$Prerelease = $true,
        [string]$Name = 'Custom Settings 2.0.0-rc.1+build.5',
        [string]$Body = 'Maintainer notes to preserve.',
        [string[]]$Assets = @('CustomSettings.zip')
    )
    $assetObjects = @($Assets | ForEach-Object { [ordered]@{ name = $_ } })
    $payload = [ordered]@{
        id = $Id; tag_name = $Tag; draft = $Draft; prerelease = $Prerelease
        name = $Name; body = $Body; assets = $assetObjects
    }
    return ($payload | ConvertTo-Json -Depth 8 -Compress)
}

function New-ReleaseResponse {
    param([long]$Id = 42, [string]$Tag = 'v2.0.0-rc.1+build.5', [bool]$Draft = $true,
        [bool]$Prerelease = $true, [string]$Name = 'Custom Settings 2.0.0-rc.1+build.5',
        [string]$Body = 'Maintainer notes to preserve.', [string[]]$Assets = @('CustomSettings.zip'))
    New-IncludedResponse -Status 200 -ExitCode 0 -Body (New-ReleasePayload -Id $Id -Tag $Tag -Draft $Draft -Prerelease $Prerelease -Name $Name -Body $Body -Assets $Assets)
}

function New-NotFoundResponse {
    New-IncludedResponse -Status 404 -ExitCode 1 -Body '{"message":"Not Found"}'
}

function New-DraftRefResponse {
    param([long]$Id = 42, [bool]$Draft = $true)
    $draftJson = if ($Draft) { 'true' } else { 'false' }
    New-NativeResult -StdOut "{`"data`":{`"repository`":{`"release`":{`"databaseId`":$Id,`"isDraft`":$draftJson}}}}"
}

function New-No-DraftResponse {
    New-NativeResult -StdOut '{"data":{"repository":{"release":null}}}'
}

function New-DraftLookupResponses {
    param([string]$Tag = 'v2.0.0-rc.1+build.5', [long]$Id = 42, [bool]$Prerelease = $true,
        [string]$Name = 'Maintainer edited title', [string]$Body = "Maintainer notes`nwith two lines.",
        [string[]]$Assets = @('CustomSettings.zip'))
    return @(
        (New-NotFoundResponse),
        (New-DraftRefResponse -Id $Id -Draft $true),
        (New-ReleaseResponse -Id $Id -Tag $Tag -Draft $true -Prerelease $Prerelease -Name $Name -Body $Body -Assets $Assets)
    )
}

function Get-CallSummary {
    param($State)
    return (($State.Calls | ForEach-Object { $_ -join ' ' }) -join "`n")
}

$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-draft-release-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)
$tag = 'v2.0.0-rc.1+build.5'
$title = 'Custom Settings 2.0.0-rc.1+build.5'
$zipPath = Join-Path $testTemp 'CustomSettings.zip'
$otherPath = Join-Path $testTemp 'Other.zip'
$emptyZipPath = Join-Path $testTemp 'Empty/CustomSettings.zip'
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $emptyZipPath))
[IO.File]::WriteAllBytes($zipPath, [byte[]](1, 2, 3, 4))
[IO.File]::WriteAllBytes($otherPath, [byte[]](1, 2, 3, 4))
[IO.File]::WriteAllBytes($emptyZipPath, [byte[]]::new(0))

try {
    Write-Host '[HTTP and GraphQL response classification fails closed]'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput '' -ExitCode 1 -Context 'Test REST' } 'no parseable HTTP status and headers' 'absent headers are not treated as not found'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 404 Not Found`r`n" -ExitCode 1 -Context 'Test REST' } 'no complete header terminator' 'headers without a terminator are rejected'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 404 Not Found`r`n`r`n{}" -ExitCode 0 -Context 'Test REST' } 'failed with exit code 0 and HTTP status 404' 'HTTP 404 with exit zero is not confirmed absence'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 500 Bad Gateway`r`n`r`n{}" -ExitCode 1 -Context 'Test REST' } 'failed with exit code 1 and HTTP status 500' 'server error does not mean absent or published'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 200 OK`r`n`r`nnot json" -ExitCode 0 -Context 'Test REST' } 'could not be parsed' 'malformed success JSON fails'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 200 OK`r`n`r`n[]" -ExitCode 0 -Context 'Test REST' } 'not a single release JSON object' 'array is not a release object'
    Assert-Throws { ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/2.0 200 OK`r`n`r`n{}" -ExitCode 1 -Context 'Test REST' } 'failed with exit code 1 and HTTP status 200' 'HTTP 200 with nonzero exit fails'
    $notFound = ConvertFrom-GhIncludedResponse -StandardOutput "HTTP/1.1 404 Not Found`r`n`r`n{}" -ExitCode 1 -Context 'Test REST'
    Assert-Equal $false $notFound.Exists 'only observed 404 plus nonzero is parsed as absence'
    Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput '' -ExitCode 1 } '^GitHub GraphQL draft lookup failed with exit code 1' 'GraphQL transport/API failure fails'
    Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"errors":[{"message":"nope"}],"data":null}' -ExitCode 0 } 'returned errors' 'GraphQL errors fail even with exit zero'
    Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"data":{"repository":{}}}' -ExitCode 0 } 'missing the release property' 'missing GraphQL release property is not null release'
    Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"data":{"repository":{"release":{"databaseId":0,"isDraft":true}}}}' -ExitCode 0 } 'positive integer databaseId' 'zero database id is ambiguous'
    Assert-Throws { ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"data":{"repository":{"release":{"databaseId":42,"isDraft":"true"}}}}' -ExitCode 0 } 'unambiguous boolean isDraft' 'string isDraft is rejected'
    $noReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"data":{"repository":{"release":null}}}' -ExitCode 0
    Assert-Equal $false $noReference.Exists 'explicit GraphQL null release means absent'
    $nonDraftReference = ConvertFrom-GhDraftReferenceResponse -StandardOutput '{"data":{"repository":{"release":{"databaseId":42,"isDraft":false}}}}' -ExitCode 0
    Assert-Equal $false $nonDraftReference.IsDraft 'non-draft GraphQL reference is surfaced for contradiction handling'

    Write-Host '[input validation happens before any gh call]'
    $state = New-FakeGh
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'not-a-repository' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'explicit owner/name pair' 'invalid repository fails before lookup'
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $otherPath -Title $title -GhInvoker $script:FakeInvoker } 'only supported release asset is CustomSettings\.zip' 'unexpected asset name is never uploaded'
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath (Join-Path $testTemp 'missing/CustomSettings.zip') -Title $title -GhInvoker $script:FakeInvoker } 'fresh CustomSettings\.zip was not found' 'missing fresh archive is rejected'
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $emptyZipPath -Title $title -GhInvoker $script:FakeInvoker } 'is empty' 'empty archive is rejected'
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title '  ' -GhInvoker $script:FakeInvoker } 'A release title is required' 'whitespace title is rejected'
    Assert-Equal 0 $state.Calls.Count 'validation failures never invoke gh'

    Write-Host '[a published release is rejected before any mutation]'
    $fake = New-FakeGh @((New-ReleaseResponse -Draft $false -Prerelease $false -Name 'Human published title' -Body 'Human published notes'))
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } "is published; refusing to modify its title, notes, flags, or assets" 'published release refuses modification'
    Assert-Equal 1 $fake.Calls.Count 'published release stops after initial REST lookup'
    Assert-Match (Get-CallSummary $fake) '^api --include --method GET ' 'published rejection calls no mutating command'
    $fake = New-FakeGh @((New-ReleaseResponse -Draft $true))
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'unexpectedly returned a draft' 'REST tag lookup never trusts a draft as published'
    Assert-Equal 1 $fake.Calls.Count 'REST draft contradiction fails before GraphQL or mutation'

    Write-Host '[absence confirmed by REST 404 plus GraphQL null creates exactly one draft and verifies read-back]'
    $notes = "Initial notes`nSecond line."
    $fake = New-FakeGh @(
        (New-NotFoundResponse), (New-No-DraftResponse), (New-NativeResult),
        (New-NotFoundResponse), (New-DraftRefResponse -Id 51 -Draft $true),
        (New-ReleaseResponse -Id 51 -Tag $tag -Draft $true -Prerelease $false -Name $title -Body $notes -Assets @('CustomSettings.zip'))
    )
    $result = Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -Notes $notes -GhInvoker $script:FakeInvoker
    Assert-Equal 'CreatedDraft' $result.Action 'successful create returns CreatedDraft'
    Assert-Equal $false $result.ExistingAsset 'fresh draft has no existing expected asset'
    Assert-Equal 0 @($result.UnexpectedAssets).Count 'fresh draft reports no unexpected assets'
    Assert-Equal 6 $fake.Calls.Count 'create uses lookup, create, and read-back only'
    Assert-Equal "api --include --method GET repos/owner/repo/releases/tags/$([Uri]::EscapeDataString($tag))" ($fake.Calls[0] -join ' ') 'REST lookup uses the explicitly encoded literal tag'
    Assert-Equal 'api graphql --method POST' ($fake.Calls[1][0..3] -join ' ') 'draft reference uses GraphQL POST before creation'
    Assert-Equal "tagName=$tag" $fake.Calls[1][-1] 'GraphQL draft lookup sends the literal tag as a typed variable'
    $createArgs = @('release', 'create', '--repo', 'owner/repo', '--draft', '--verify-tag', '--title', $title, '--notes', $notes, $tag, [IO.Path]::GetFullPath($zipPath))
    Assert-Equal ($createArgs -join '|') ($fake.Calls[2] -join '|') 'create supplies only the requested title and notes with no prerelease flag'
    Assert-Equal 'repos/owner/repo/releases/51' $fake.Calls[5][-1] 'read-back fetches full metadata for the exact created release id'
    $summary = Get-CallSummary $fake
    Assert-True ($summary -cnotmatch '(?m)^release (edit|delete|publish)') 'create performs no edit, delete, or publish command'
    Assert-True ($summary -cnotmatch '--prerelease|--clobber') 'create neither sets prerelease nor clobbers assets'

    Write-Host '[omitted notes keep the default only for newly created drafts]'
    $defaultNotes = 'Draft release for tag.'
    $fake = New-FakeGh @(
        (New-NotFoundResponse), (New-No-DraftResponse), (New-NativeResult),
        (New-NotFoundResponse), (New-DraftRefResponse -Id 52 -Draft $true),
        (New-ReleaseResponse -Id 52 -Tag $tag -Draft $true -Prerelease $false -Name $title -Body $defaultNotes)
    )
    $result = Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker
    Assert-Equal 'CreatedDraft' $result.Action 'default-notes create succeeds'
    Assert-Equal 'Draft release for tag.' $fake.Calls[2][($fake.Calls[2].IndexOf('--notes') + 1)] 'default notes are supplied only as create input'
    Assert-True (($fake.Calls[2] -join ' ') -cnotmatch '--prerelease') 'a prerelease tag does not add a prerelease flag at create'

    Write-Host '[failed create retains any possible draft and never cleans up]'
    $fake = New-FakeGh @(
        (New-NotFoundResponse), (New-No-DraftResponse),
        (New-NativeResult -ExitCode 1 -StdErr 'permission denied')
    )
    Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -Notes $notes -GhInvoker $script:FakeInvoker } 'gh release create failed with exit code 1\. A draft may have been created.*retained.*permission denied' 'failed create reports possible retained draft and diagnostic'
    Assert-Equal 3 $fake.Calls.Count 'failed create does not attempt cleanup'
    Assert-True ((Get-CallSummary $fake) -cnotmatch '(?m)^release (delete|edit|publish)') 'create failure invokes no cleanup or publication'

    Write-Host '[create read-back rejects altered flags, title, or unexpected assets without editing]'
    $fake = New-FakeGh @(
        (New-NotFoundResponse), (New-No-DraftResponse), (New-NativeResult),
        (New-NotFoundResponse), (New-DraftRefResponse -Id 53 -Draft $true),
        (New-ReleaseResponse -Id 53 -Tag $tag -Draft $true -Prerelease $true -Name $title -Body $notes)
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -Notes $notes -GhInvoker $script:FakeInvoker } 'found a prerelease flag that this workflow did not set.*retained draft was not edited' 'create read-back rejects an unexpected prerelease flag'
    Assert-Equal 6 $fake.Calls.Count 'unexpected prerelease flag stops after read-back'
    Assert-True ((Get-CallSummary $fake) -cnotmatch '(?m)^release (edit|delete|publish)|--prerelease') 'no automatic flag repair occurs'
    $fake = New-FakeGh @(
        (New-NotFoundResponse), (New-No-DraftResponse), (New-NativeResult),
        (New-NotFoundResponse), (New-DraftRefResponse -Id 54 -Draft $true),
        (New-ReleaseResponse -Id 54 -Tag $tag -Draft $true -Prerelease $false -Name $title -Body $notes -Assets @('CustomSettings.zip', 'extra.txt'))
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -Notes $notes -GhInvoker $script:FakeInvoker } 'found unexpected assets: extra\.txt.*retained, not deleted' 'create read-back reports and retains unexpected assets'
    Assert-Equal 6 $fake.Calls.Count 'unexpected created asset does not trigger follow-up mutation'

    Write-Host '[existing draft preserves title, notes, prerelease state, and unexpected assets]'
    $preservedAssets = @('CustomSettings.zip', 'notes.txt', 'OTHER.BIN')
    $initial = @(New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer edited title' -Body "Maintainer notes`nwith two lines." -Assets $preservedAssets)
    $fake = New-FakeGh @(
        $initial
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer edited title' -Body "Maintainer notes`nwith two lines." -Assets $preservedAssets)
        (New-NativeResult)
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer edited title' -Body "Maintainer notes`nwith two lines." -Assets $preservedAssets)
    )
    $warnings = $null
    $result = Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title 'Ignored for an existing draft' -Notes 'Also ignored for preserved notes' -GhInvoker $script:FakeInvoker -WarningVariable warnings -WarningAction Continue
    $warningText = @($warnings | ForEach-Object { $_.ToString() }) -join "`n"
    Assert-Match $warningText 'unexpected assets.*left untouched and are never deleted' 'unexpected existing assets produce a visible warning'
    Assert-Match $warningText 'notes\.txt' 'warning names retained notes asset'
    Assert-Match $warningText 'OTHER\.BIN' 'warning names retained OTHER asset'
    Assert-Equal 'UpdatedDraft' $result.Action 'existing draft update reports UpdatedDraft'
    Assert-Equal 'Maintainer edited title' $result.Title 'existing maintainer title is preserved and reported'
    Assert-Equal "Maintainer notes`nwith two lines." $result.Notes 'existing notes are preserved and reported'
    Assert-Equal $true $result.Prerelease 'existing prerelease choice is preserved and reported'
    Assert-Equal $true $result.ExistingAsset 'existing expected zip is reported as replaced'
    Assert-Equal 2 @($result.UnexpectedAssets).Count 'both unexpected assets are reported'
    Assert-Equal 10 $fake.Calls.Count 'existing draft flow performs initial lookup, immediate recheck, upload, and read-back'
    $expectedUpload = @('release', 'upload', '--clobber', '--repo', 'owner/repo', $tag, [IO.Path]::GetFullPath($zipPath))
    Assert-Equal ($expectedUpload -join '|') ($fake.Calls[6] -join '|') 'upload replaces only the expected archive using the inspected draft'
    $summary = Get-CallSummary $fake
    Assert-True ($summary -cnotmatch '(?m)^release (create|edit|delete|publish)') 'existing draft never creates another release or edits metadata'
    Assert-True ($summary -cnotmatch '--prerelease|--title|--notes') 'existing draft commands contain no metadata or prerelease flags'

    Write-Host '[an existing draft without the expected asset receives it while preserving other assets]'
    $initial = @(New-DraftLookupResponses -Tag $tag -Id 55 -Prerelease $false -Name 'Human title' -Body 'Human notes' -Assets @('manual.pdf'))
    $fake = New-FakeGh @(
        $initial
        (New-DraftLookupResponses -Tag $tag -Id 55 -Prerelease $false -Name 'Human title' -Body 'Human notes' -Assets @('manual.pdf'))
        (New-NativeResult)
        (New-DraftLookupResponses -Tag $tag -Id 55 -Prerelease $false -Name 'Human title' -Body 'Human notes' -Assets @('CustomSettings.zip', 'manual.pdf'))
    )
    $warnings = $null
    $result = Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker -WarningVariable warnings -WarningAction Continue
    Assert-Equal 'UpdatedDraft' $result.Action 'missing expected asset is added to an existing draft'
    Assert-Equal $false $result.ExistingAsset 'result records that no expected asset existed before upload'
    Assert-Equal 'manual.pdf' (@($result.UnexpectedAssets) -join ',') 'manual asset remains reported as unexpected and preserved'
    Assert-Match (($warnings | ForEach-Object { $_.ToString() }) -join ' ') 'manual\.pdf' 'warning identifies the manual asset'

    Write-Host '[case variants and duplicate expected asset names are refused before upload]'
    $fake = New-FakeGh @(New-DraftLookupResponses -Tag $tag -Id 42 -Assets @('customsettings.zip'))
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker -WarningAction SilentlyContinue } "unexpected case variant 'customsettings.zip'.*refusing a replacement" 'case-variant archive name is not clobbered'
    Assert-Equal 3 $fake.Calls.Count 'case variant fails after initial lookup only'
    $fake = New-FakeGh @(New-DraftLookupResponses -Tag $tag -Id 42 -Assets @('CustomSettings.zip', 'CustomSettings.zip'))
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } "reports more than one 'CustomSettings\.zip' asset; refusing to guess" 'duplicate expected archive names are not guessed'
    Assert-Equal 3 $fake.Calls.Count 'duplicate assets fail before recheck or upload'

    Write-Host '[publication or state drift discovered by the immediate pre-upload recheck prevents upload]'
    $before = @(New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    $fake = New-FakeGh @(
        $before
        (New-ReleaseResponse -Id 42 -Tag $tag -Draft $false -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes')
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'Read immediately before upload did not confirm the same literal-tag draft' 'recheck detects publication racing after the first lookup'
    Assert-Equal 4 $fake.Calls.Count 'published recheck stops before mutation'
    Assert-True (@((Get-CallSummary $fake) -split "`n" | Where-Object { $_ -cmatch '^release ' }).Count -eq 0) 'recheck rejection executes no gh release subcommand'

    $fake = New-FakeGh @(
        $before
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Concurrently edited title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'Read immediately before upload found that the existing draft title changed' 'recheck detects a changed title'
    Assert-Equal 6 $fake.Calls.Count 'changed title stops before upload'

    $fake = New-FakeGh @(
        $before
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $false -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'Read immediately before upload found that the existing draft prerelease choice changed' 'recheck detects a prerelease flag change'
    Assert-Equal 6 $fake.Calls.Count 'changed prerelease flag stops before upload'

    $fake = New-FakeGh @(
        $before
        (New-NotFoundResponse), (New-No-DraftResponse)
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } "Existing draft for 'v2\.0\.0-rc\.1\+build\.5' disappeared before upload; refusing to create" 'disappeared draft is not recreated'
    Assert-Equal 5 $fake.Calls.Count 'disappearance stops before upload'

    Write-Host '[upload failures and unsafe read-back states are reported with the draft retained]'
    $baseExisting = @(
        $before
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    )
    $fake = New-FakeGh @(
        $baseExisting
        (New-NativeResult -ExitCode 1 -StdErr 'connection reset by peer')
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'gh release upload --clobber failed with exit code 1.*not atomic.*draft is retained.*connection reset by peer' 'failed clobber is not treated as success'
    Assert-Equal 7 $fake.Calls.Count 'failed upload performs no cleanup or follow-up mutation'
    Assert-True ((Get-CallSummary $fake) -cnotmatch '(?m)^release (create|edit|delete|publish)') 'failed upload invokes no compensating destructive action'

    $withManual = @(New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip', 'manual.pdf'))
    $fake = New-FakeGh @(
        $withManual
        $withManual
        (New-NativeResult)
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker -WarningAction SilentlyContinue } 'Read-back after upload found that unexpected assets changed.*nothing was deleted or repaired automatically' 'read-back detects lost manual asset'
    Assert-Equal 10 $fake.Calls.Count 'lost manual asset triggers no automatic repair'

    $fake = New-FakeGh @(
        $baseExisting
        (New-NativeResult)
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $true -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @())
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'Read-back after upload did not confirm exactly one CustomSettings\.zip.*retained for inspection' 'read-back requires the expected asset to exist'
    Assert-Equal 10 $fake.Calls.Count 'missing post-upload asset is reported without another mutation'

    $fake = New-FakeGh @(
        $baseExisting
        (New-NativeResult)
        (New-DraftLookupResponses -Tag $tag -Id 42 -Prerelease $false -Name 'Maintainer title' -Body 'Maintainer notes' -Assets @('CustomSettings.zip'))
    )
    $null = Assert-Throws { Update-DraftRelease -Tag $tag -Repository 'owner/repo' -ZipPath $zipPath -Title $title -GhInvoker $script:FakeInvoker } 'Read-back after upload found that the existing draft prerelease choice changed' 'read-back detects a changed prerelease flag'
    Assert-Equal 10 $fake.Calls.Count 'post-upload flag drift stops without repair'
} finally {
    if (Test-Path -LiteralPath $testTemp) { Remove-Item -LiteralPath $testTemp -Recurse -Force }
}

Complete-Suite 'DraftReleaseTests'
