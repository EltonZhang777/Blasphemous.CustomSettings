#requires -Version 7.2
# Disposable local Git fixtures only: no network, repository remotes, or real tags are touched.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$toolsDirectory = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolsDirectory 'Invoke-NativeProcess.ps1')
. (Join-Path $toolsDirectory 'ReleaseVersion.ps1')
. (Join-Path $toolsDirectory 'ReleaseAncestry.ps1')

$script:assertions = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
    $script:assertions++
}

function Assert-Equal {
    param([string]$Expected, [string]$Actual, [string]$Message)
    if (-not [string]::Equals($Expected, $Actual, [StringComparison]::OrdinalIgnoreCase)) {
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

function Invoke-FixtureGit {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    $result = Invoke-NativeProcess -FilePath 'git' -Arguments (@('-C', $Repository) + $Arguments)
    if ($result.ExitCode -ne 0) {
        $detail = ($result.StdErr + "`n" + $result.StdOut).Trim()
        throw "Fixture git $($Arguments -join ' ') failed with exit code $($result.ExitCode): $detail"
    }
    $result.StdOut.Trim()
}

function Add-FixtureCommit {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)][string]$Content,
        [Parameter(Mandatory)][string]$Message
    )
    [IO.File]::WriteAllText((Join-Path $Repository $FileName), $Content)
    [void](Invoke-FixtureGit $Repository @('add', '--', $FileName))
    [void](Invoke-FixtureGit $Repository @('commit', '--quiet', '-m', $Message))
    Invoke-FixtureGit $Repository @('rev-parse', 'HEAD')
}

$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('dsh-release-ancestry-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixtureRoot)
$remote = Join-Path $fixtureRoot 'remote.git'
$seed = Join-Path $fixtureRoot 'seed'
$checkout = Join-Path $fixtureRoot 'checkout'

try {
    [void](Invoke-FixtureGit $fixtureRoot @('init', '--bare', '--quiet', '--initial-branch=main', $remote))
    [void](Invoke-FixtureGit $fixtureRoot @('init', '--quiet', '--initial-branch=main', $seed))
    foreach ($setting in @(
        @('user.name', 'Release Ancestry Test'),
        @('user.email', 'release-ancestry@example.invalid'),
        @('commit.gpgsign', 'false'),
        @('tag.gpgsign', 'false'),
        @('core.autocrlf', 'false')
    )) {
        [void](Invoke-FixtureGit $seed @('config', $setting[0], $setting[1]))
    }

    Write-Host '[Ancestry] build a disposable origin with advancing main history'
    $m1 = Add-FixtureCommit -Repository $seed -FileName 'history.txt' -Content "main one`n" -Message 'main one'
    $m2 = Add-FixtureCommit -Repository $seed -FileName 'history.txt' -Content "main two`n" -Message 'main two'
    [void](Invoke-FixtureGit $seed @('remote', 'add', 'origin', $remote))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'main'))
    [void](Invoke-FixtureGit $fixtureRoot @('clone', '--quiet', $remote, $checkout))

    $m3 = Add-FixtureCommit -Repository $seed -FileName 'history.txt' -Content "main three`n" -Message 'main three'
    [void](Invoke-FixtureGit $seed @('tag', 'v3.0.0', $m3))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'main'))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'refs/tags/v3.0.0'))
    [void](Invoke-FixtureGit $checkout @('fetch', '--quiet', 'origin', 'refs/tags/v3.0.0:refs/tags/v3.0.0'))
    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', 'refs/tags/v3.0.0'))

    Write-Host '[Ancestry] equal to freshly fetched main tip qualifies despite stale origin/main'
    Assert-Equal $m2 (Invoke-FixtureGit $checkout @('rev-parse', 'refs/remotes/origin/main')) 'the disposable checkout starts with a stale origin/main'
    $result = Resolve-ReleaseAncestry -Tag 'v3.0.0' -RepositoryPath $checkout
    Assert-Equal 'v3.0.0' $result.Tag 'literal tag is returned'
    Assert-Equal $m3 $result.TagCommit 'lightweight tag resolves to its commit'
    Assert-Equal $m3 $result.HeadCommit 'checked-out HEAD is the tag commit'
    Assert-Equal $m3 $result.MainCommit 'fresh fetch advances origin/main to the real remote tip'
    Assert-Equal $m3 (Invoke-FixtureGit $checkout @('rev-parse', 'refs/remotes/origin/main')) 'the remote-tracking ref was actually refreshed'

    Write-Host '[Ancestry] reachable earlier commits and annotated tags qualify'
    [void](Invoke-FixtureGit $seed @('tag', 'v1.0.0', $m1))
    [void](Invoke-FixtureGit $seed @('tag', '-a', 'v2.0.0-rc.1+build.5', '-m', 'annotated release fixture', $m2))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'refs/tags/v1.0.0', 'refs/tags/v2.0.0-rc.1+build.5'))
    [void](Invoke-FixtureGit $checkout @('fetch', '--quiet', '--tags', 'origin'))
    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', 'refs/tags/v1.0.0'))
    $result = Resolve-ReleaseAncestry -Tag 'v1.0.0' -RepositoryPath $checkout
    Assert-Equal $m1 $result.TagCommit 'earlier lightweight tag resolves to its commit'
    Assert-Equal $m1 $result.HeadCommit 'HEAD is the earlier tagged commit'
    Assert-Equal $m3 $result.MainCommit 'main tip remains later than the tagged commit'

    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', 'refs/tags/v2.0.0-rc.1+build.5'))
    $tagObject = Invoke-FixtureGit $checkout @('rev-parse', 'refs/tags/v2.0.0-rc.1+build.5')
    Assert-True ($tagObject -ne $m2) 'the annotated tag is a distinct tag object'
    $result = Resolve-ReleaseAncestry -Tag 'v2.0.0-rc.1+build.5' -RepositoryPath $checkout
    Assert-Equal $m2 $result.TagCommit 'annotated tag peels to its underlying commit'
    Assert-Equal $m2 $result.HeadCommit 'HEAD is the annotated tag commit'
    Assert-Equal $m3 $result.MainCommit 'annotated tag commit is an ancestor of main'

    Write-Host '[Ancestry] divergent tagged commit is rejected'
    [void](Invoke-FixtureGit $seed @('switch', '--quiet', '--create', 'divergent', $m2))
    $divergent = Add-FixtureCommit -Repository $seed -FileName 'divergent.txt' -Content "not merged into main`n" -Message 'divergent release candidate'
    [void](Invoke-FixtureGit $seed @('tag', 'v1.5.0', $divergent))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'refs/tags/v1.5.0'))
    [void](Invoke-FixtureGit $checkout @('fetch', '--quiet', 'origin', 'refs/tags/v1.5.0:refs/tags/v1.5.0'))
    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', 'refs/tags/v1.5.0'))
    $message = Assert-Throws { Resolve-ReleaseAncestry -Tag 'v1.5.0' -RepositoryPath $checkout } 'not reachable from freshly fetched origin/main' 'a divergent branch commit cannot qualify through a tag'
    Assert-Match $message ([regex]::Escape($divergent)) 'failure names the divergent tagged commit'
    Assert-Match $message ([regex]::Escape($m3)) 'failure names the fresh main tip'
    $ancestorCheck = Invoke-NativeProcess -FilePath 'git' -Arguments @('-C', $checkout, 'merge-base', '--is-ancestor', $divergent, $m3)
    Assert-True ($ancestorCheck.ExitCode -eq 1) 'independent merge-base check confirms divergence'

    Write-Host '[Ancestry] unreachable root commit is rejected'
    $orphanTree = Invoke-FixtureGit $seed @('rev-parse', ($m3 + '^{tree}'))
    $orphan = Invoke-FixtureGit $seed @('commit-tree', $orphanTree, '-m', 'unreachable orphan fixture')
    Assert-True ($orphan -match '\A[0-9a-f]{40,64}\z') 'fixture produced an orphan commit'
    [void](Invoke-FixtureGit $seed @('tag', 'v9.9.9', $orphan))
    [void](Invoke-FixtureGit $seed @('push', '--quiet', 'origin', 'refs/tags/v9.9.9'))
    [void](Invoke-FixtureGit $checkout @('fetch', '--quiet', 'origin', 'refs/tags/v9.9.9:refs/tags/v9.9.9'))
    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', 'refs/tags/v9.9.9'))
    $null = Assert-Throws { Resolve-ReleaseAncestry -Tag 'v9.9.9' -RepositoryPath $checkout } 'not reachable from freshly fetched origin/main' 'an orphan commit cannot qualify through a tag'
    $ancestorCheck = Invoke-NativeProcess -FilePath 'git' -Arguments @('-C', $checkout, 'merge-base', '--is-ancestor', $orphan, $m3)
    Assert-True ($ancestorCheck.ExitCode -eq 1) 'independent merge-base check confirms unreachability'

    Write-Host '[Ancestry] mismatched checkout, missing tag, and malformed input fail'
    [void](Invoke-FixtureGit $checkout @('checkout', '--quiet', '--detach', $m3))
    $null = Assert-Throws { Resolve-ReleaseAncestry -Tag 'v1.0.0' -RepositoryPath $checkout } 'Checked-out HEAD.*is not the commit named by release tag' 'the tag must name the checked-out commit'
    $null = Assert-Throws { Resolve-ReleaseAncestry -Tag 'v7.7.7' -RepositoryPath $checkout } 'Could not resolve release tag' 'a valid but nonexistent tag fails'
    $null = Assert-Throws { Resolve-ReleaseAncestry -Tag 'V1.0.0' -RepositoryPath $checkout } 'Invalid release tag' 'a malformed tag fails before git is consulted'

    Write-Host "PASS: $script:assertions assertions in disposable Git fixtures."
} finally {
    if (Test-Path -LiteralPath $fixtureRoot) {
        Remove-Item -LiteralPath $fixtureRoot -Recurse -Force
    }
}
