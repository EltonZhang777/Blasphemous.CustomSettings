Set-StrictMode -Version Latest

function Resolve-ReleaseAncestry {
    <#
    .SYNOPSIS
    Freshly fetches origin/main and requires the checked-out tag commit to be
    reachable from that fetched tip.

    .DESCRIPTION
    The remote-tracking ref is force-updated from origin's main branch for this
    check; an existing stale origin/main is not trusted. Both lightweight and
    annotated tags are peeled to their commit. Exit code 1 from merge-base means
    "not an ancestor" and fails; any other error is surfaced. All arguments are
    passed directly to git without shell evaluation.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Tag,

        [Parameter(Mandatory)]
        [string]$RepositoryPath
    )

    # Refuse malformed input here too, so this helper is safe when used alone.
    [void](ConvertTo-ReleaseVersion -Tag $Tag)
    $repository = [IO.Path]::GetFullPath($RepositoryPath)
    if (-not [IO.Directory]::Exists($repository)) {
        throw "Git repository directory was not found: $repository"
    }

    $fetch = Invoke-NativeProcess -FilePath 'git' -Arguments @(
        '-C', $repository, 'fetch', '--no-tags', '--force',
        'origin', '+refs/heads/main:refs/remotes/origin/main'
    )
    if ($fetch.ExitCode -ne 0) {
        $detail = ($fetch.StdErr + "`n" + $fetch.StdOut).Trim()
        throw "Could not freshly fetch origin/main (git exit code $($fetch.ExitCode)): $detail"
    }

    $tagCommit = Get-GitCommit -Repository $repository -Revision "refs/tags/$Tag^{commit}" -Description "release tag '$Tag'"
    $headCommit = Get-GitCommit -Repository $repository -Revision 'HEAD^{commit}' -Description 'checked-out HEAD'
    $mainCommit = Get-GitCommit -Repository $repository -Revision 'refs/remotes/origin/main^{commit}' -Description 'freshly fetched origin/main'

    if (-not [string]::Equals($tagCommit, $headCommit, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Checked-out HEAD ($headCommit) is not the commit named by release tag '$Tag' ($tagCommit)."
    }

    $ancestry = Invoke-NativeProcess -FilePath 'git' -Arguments @(
        '-C', $repository, 'merge-base', '--is-ancestor', $tagCommit, $mainCommit
    )
    if ($ancestry.ExitCode -eq 1) {
        throw "Release tag '$Tag' names commit $tagCommit, which is not reachable from freshly fetched origin/main at $mainCommit."
    }
    if ($ancestry.ExitCode -ne 0) {
        $detail = ($ancestry.StdErr + "`n" + $ancestry.StdOut).Trim()
        throw "Could not check release ancestry (git exit code $($ancestry.ExitCode)): $detail"
    }

    [pscustomobject]@{
        Tag = $Tag
        TagCommit = $tagCommit
        HeadCommit = $headCommit
        MainCommit = $mainCommit
        RepositoryPath = $repository
    }
}

function Get-GitCommit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string]$Revision,
        [Parameter(Mandatory)][string]$Description
    )
    $result = Invoke-NativeProcess -FilePath 'git' -Arguments @(
        '-C', $Repository, 'rev-parse', '--verify', '--quiet', $Revision
    )
    if ($result.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($result.StdOut)) {
        $detail = ($result.StdErr + "`n" + $result.StdOut).Trim()
        throw "Could not resolve $Description as a commit (git exit code $($result.ExitCode)): $detail"
    }
    $commit = $result.StdOut.Trim()
    if ($commit -notmatch '\A[0-9a-fA-F]{40,64}\z') {
        throw "Git returned an unexpected object id while resolving $Description."
    }
    $commit.ToLowerInvariant()
}
