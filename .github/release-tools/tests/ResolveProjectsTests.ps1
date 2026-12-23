#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$resolveScript = Join-Path $repositoryRoot '.github/release-tools/Resolve-Projects.ps1'
$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-resolve-projects-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)

function New-ProjectFixture {
    param([string]$Name, [string[]]$RelativeFiles, [string[]]$Directories = @())
    $root = Join-Path $testTemp $Name
    [void][IO.Directory]::CreateDirectory($root)
    foreach ($relative in $Directories) {
        [void][IO.Directory]::CreateDirectory((Join-Path $root $relative))
    }
    foreach ($relative in $RelativeFiles) {
        $path = Join-Path $root $relative
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllText($path, '', $script:utf8NoBom)
    }
    return $root
}

function Invoke-Resolver {
    param([string]$Root, [string]$GithubEnv)
    Invoke-WithEnvironment @{ GITHUB_ENV = $GithubEnv } {
        Push-Location -LiteralPath $Root
        try { & $resolveScript } finally { Pop-Location }
    }
}

try {
    Write-Host '[one root solution and one nested Mod project]'
    $validRoot = New-ProjectFixture -Name 'valid with spaces' -RelativeFiles @(
        'Release Candidate.sln',
        'Blasphemous.CustomSettings/Custom Settings.csproj',
        'docs/nested.sln',
        'Other/Unrelated.csproj'
    )
    $envFile = Join-Path $testTemp 'valid-env'
    [IO.File]::WriteAllText($envFile, '', $script:utf8NoBom)
    Invoke-Resolver -Root $validRoot -GithubEnv $envFile
    $expectedSolution = [IO.Path]::GetFullPath((Join-Path $validRoot 'Release Candidate.sln'))
    $expectedProject = [IO.Path]::GetFullPath((Join-Path $validRoot 'Blasphemous.CustomSettings/Custom Settings.csproj'))
    Assert-Equal "SOLUTION=$expectedSolution`nMOD_PROJECT=$expectedProject`n" (([IO.File]::ReadAllText($envFile)).Replace("`r`n", "`n")) 'resolver exports exactly the absolute root solution and nested Mod project'

    Write-Host '[the checked-in CustomSettings layout resolves to the real project files]'
    $repositoryEnv = Join-Path $testTemp 'repository-env'
    [IO.File]::WriteAllText($repositoryEnv, '', $script:utf8NoBom)
    Invoke-Resolver -Root $repositoryRoot -GithubEnv $repositoryEnv
    $lineValues = @{}
    foreach ($line in ((Get-Content -LiteralPath $repositoryEnv) | Where-Object { $_ -ne '' })) {
        $name, $value = $line -split '=', 2
        $lineValues[$name] = $value
    }
    Assert-Equal ([IO.Path]::GetFullPath((Join-Path $repositoryRoot 'Blasphemous.CustomSettings.sln'))) $lineValues['SOLUTION'] 'live layout resolves the root solution'
    Assert-Equal ([IO.Path]::GetFullPath((Join-Path $repositoryRoot 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'))) $lineValues['MOD_PROJECT'] 'live layout resolves the nested Mod project'

    Write-Host '[blank or absent GITHUB_ENV fails before discovery]'
    foreach ($value in @($null, '', " `t`r`n")) {
        $errorRecord = Assert-Throws { Invoke-Resolver -Root $validRoot -GithubEnv $value } '^GITHUB_ENV is required to export the resolved project paths\.$' 'blank GITHUB_ENV is rejected'
    }

    Write-Host '[zero solutions, two solutions, zero Mod projects, and two Mod projects are rejected without export]'
    $invalidCases = @(
        @{ Name = 'no-root-solution'; Files = @('Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'); Directories = @(); Pattern = '^Expected exactly one root solution; found 0\.$' },
        @{ Name = 'two-root-solutions'; Files = @('One.sln', 'Two.sln', 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'); Directories = @(); Pattern = '^Expected exactly one root solution; found 2\.$' },
        @{ Name = 'no-mod-project'; Files = @('One.sln', 'Other/Other.csproj'); Directories = @('Blasphemous.CustomSettings'); Pattern = '^Expected exactly one Mod project; found 0\.$' },
        @{ Name = 'two-mod-projects'; Files = @('One.sln', 'Blasphemous.CustomSettings/One.csproj', 'Blasphemous.CustomSettings/Two.csproj'); Directories = @(); Pattern = '^Expected exactly one Mod project; found 2\.$' }
    )
    foreach ($case in $invalidCases) {
        $root = New-ProjectFixture -Name $case.Name -RelativeFiles $case.Files -Directories $case.Directories
        $envFile = Join-Path $testTemp ($case.Name + '-env')
        [IO.File]::WriteAllText($envFile, '', $script:utf8NoBom)
        $null = Assert-Throws { Invoke-Resolver -Root $root -GithubEnv $envFile } $case.Pattern "resolver rejects $($case.Name)"
        Assert-Equal 0 ([IO.File]::ReadAllText($envFile)).Length "rejected $($case.Name) exports no paths"
    }
} finally {
    if (Test-Path -LiteralPath $testTemp) { Remove-Item -LiteralPath $testTemp -Recurse -Force }
}

Complete-Suite 'ResolveProjectsTests'
