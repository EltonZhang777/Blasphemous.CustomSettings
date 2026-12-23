#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$workflowDirectory = Join-Path $repositoryRoot '.github/workflows'
$toolsDirectory = Join-Path $repositoryRoot '.github/release-tools'
$projectFile = Join-Path $repositoryRoot 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'

function Read-Workflow([string]$Name) {
    $path = Join-Path $workflowDirectory $Name
    if (-not [IO.File]::Exists($path)) { throw "Missing workflow: $Name" }
    Read-LfText $path
}

function Get-StepNames([string]$Text) {
    return (@([regex]::Matches($Text, '(?m)^    - name: (.+)$') | ForEach-Object { $_.Groups[1].Value }) -join ',')
}

function Get-JobBody([string]$Text, [string]$JobName) {
    $pattern = '(?ms)^  ' + [regex]::Escape($JobName) + ':\n(?<body>.*?)(?=^  [a-z0-9-]+:\n|\z)'
    $match = [regex]::Match($Text, $pattern)
    if (-not $match.Success) { throw "Could not locate job '$JobName'." }
    return $match.Groups['body'].Value
}

function Get-RunBlock([string]$Text, [string]$StepName) {
    $inStep = $false
    $collecting = $false
    $block = [Collections.Generic.List[string]]::new()
    foreach ($line in ($Text -split "`n")) {
        if (-not $inStep) {
            if ($line -ceq "    - name: $StepName") { $inStep = $true }
            continue
        }
        if (-not $collecting) {
            if ($line -ceq '      run: |') { $collecting = $true; continue }
            if ($line -cmatch '^    - name: ') { throw "Step '$StepName' has no literal run block." }
            continue
        }
        if ($line -cmatch '^        (.*)$') { [void]$block.Add($Matches[1]); continue }
        if ($line -eq '') { [void]$block.Add(''); continue }
        break
    }
    if (-not $collecting) { throw "Could not locate the run block for step '$StepName'." }
    return ($block -join "`n")
}

function Test-ConfiguredOutputGuard([string]$Condition, [string]$ActualOutput) {
    $conditionMatch = [regex]::Match($Condition, "\Asteps\.webhook\.outputs\.configured\s*(?<operator>==|!=)\s*'(?<expected>[^']+)'\z")
    if (-not $conditionMatch.Success) { throw "Unsupported webhook condition: $Condition" }
    if ($ActualOutput -cnotmatch '\Aconfigured=(?<value>[^\r\n]+)\z') { throw "Unexpected normalized webhook output: $ActualOutput" }
    $equal = [string]::Equals($Matches['value'], $conditionMatch.Groups['expected'].Value, [StringComparison]::Ordinal)
    if ($conditionMatch.Groups['operator'].Value -ceq '==') { return $equal }
    return -not $equal
}

$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-workflow-contract-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)
try {
    Write-Host '[Workflow and helper inventory]'
    $workflowNames = @(Get-ChildItem -LiteralPath $workflowDirectory -File | Sort-Object Name | ForEach-Object Name)
    Assert-Equal 'build.yml,discord.yml,release.yml,validate-pr.yml' ($workflowNames -join ',') 'only the four reference workflow filenames remain'
    foreach ($retired in @('validation.yml', 'release-notification.yml')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workflowDirectory $retired))) "retired workflow $retired is absent"
    }
    $toolFiles = @(Get-ChildItem -LiteralPath $toolsDirectory -File | Sort-Object Name | ForEach-Object Name)
    Assert-Equal 'Invoke-NativeProcess.ps1,Publish-NuGetPackage.ps1,Resolve-Projects.ps1,Update-DraftRelease.ps1' ($toolFiles -join ',') 'only the four focused production helpers exist'
    Assert-True (Test-Path -LiteralPath (Join-Path $repositoryRoot 'scripts/check-crlf.ps1') -PathType Leaf) 'the reference Check CRLF command exists'

    Write-Host '[build.yml has independent build-and-test and formatting jobs]'
    $build = Read-Workflow 'build.yml'
    Assert-Match $build '^name: Build\n' 'Build keeps the reference name'
    Assert-Match $build '(?m)^on:\n  push:\n    branches: \[ "main" \]\n' 'Build runs on pushes to main'
    Assert-Match $build '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n' 'Build has read-only permissions and pwsh defaults'
    Assert-Match $build '(?ms)^jobs:\n  build-and-test:\n    runs-on: windows-latest\n' 'build-and-test is an independent windows-latest job'
    Assert-Match $build '(?m)^  formatting:\n    runs-on: windows-latest\n' 'formatting is an independent windows-latest job'
    Assert-True ($build -cnotmatch '(?m)^    needs:|id-token|secrets\.|:\s*write\b|NuGet/|upload-artifact|download-artifact|IncludeSourceRevision') 'Build jobs stay independent and read-only'
    $buildJob = Get-JobBody $build 'build-and-test'
    $formatJob = Get-JobBody $build 'formatting'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Restore,Build,Test' (Get-StepNames $buildJob) 'build-and-test runs only checkout, resolution, restore, build, and test'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Check CRLF,Restore,Format Whitespace,Format Style' (Get-StepNames $formatJob) 'formatting runs only checkout, resolution, raw-byte gate, restore, and read-only formats'
    Assert-Equal 2 ([regex]::Matches($build, '(?m)^      uses: actions/checkout@v7$').Count) 'both Build jobs use the reference checkout action'
    Assert-Equal 2 ([regex]::Matches($build, '(?m)^      uses: actions/setup-dotnet@v6$').Count) 'both Build jobs use the reference setup-dotnet action'
    Assert-Equal 2 ([regex]::Matches($build, '(?m)^        dotnet-version: 10\.0\.x$').Count) 'both Build jobs pin .NET 10'
    Assert-Equal 2 ([regex]::Matches($build, '(?m)^      run: \./\.github/release-tools/Resolve-Projects\.ps1$').Count) 'both Build jobs use the shared project resolver'
    Assert-Match $buildJob '(?m)^      run: dotnet restore \$env:SOLUTION$' 'build-and-test restores the solution'
    Assert-Match $buildJob '(?m)^      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:DeployToGame=false$' 'build-and-test builds Release without deploying'
    Assert-Match $buildJob '(?m)^      run: dotnet test \$env:SOLUTION -c Release --no-build$' 'build-and-test runs the built test host'
    Assert-True ($buildJob -cnotmatch 'format |check-crlf|scripts/check-crlf\.ps1') 'build-and-test does not include formatting or the formatting job prerequisite'
    Assert-Equal 'dotnet restore $env:SOLUTION|dotnet format $env:SOLUTION whitespace --verify-no-changes|dotnet format $env:SOLUTION style --severity warn --verify-no-changes' (@([regex]::Matches($formatJob, '(?m)^      run: (dotnet .+)$') | ForEach-Object { $_.Groups[1].Value }) -join '|') 'formatting runs its own restore and only fmt verify commands'
    Assert-Match $formatJob '(?m)^      run: \./scripts/check-crlf\.ps1$' 'only the formatting job invokes Check CRLF'
    Assert-True ($formatJob -cnotmatch 'dotnet build|dotnet test|dotnet pack') 'formatting performs no product build, test, or pack'

    Write-Host '[validate-pr.yml mirrors independent reference jobs]'
    $validatePr = Read-Workflow 'validate-pr.yml'
    Assert-Match $validatePr '^name: Validate PR\n' 'PR workflow keeps the reference name'
    Assert-Match $validatePr '(?m)^on:\n  pull_request:\n    types: \[opened, synchronize, reopened\]\n' 'Validate PR keeps the reference activity types'
    Assert-Match $validatePr '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n' 'Validate PR has read-only permissions and pwsh defaults'
    $prBuildJob = Get-JobBody $validatePr 'build-and-test'
    $prFormatJob = Get-JobBody $validatePr 'formatting'
    Assert-Match $prBuildJob '^    runs-on: windows-latest\n' 'PR build-and-test runs on windows-latest'
    Assert-Match $prFormatJob '^    runs-on: windows-latest\n' 'PR formatting runs on windows-latest'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Restore,Build,Test' (Get-StepNames $prBuildJob) 'PR build-and-test mirrors reference steps'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Check CRLF,Restore,Format Whitespace,Format Style' (Get-StepNames $prFormatJob) 'PR formatting mirrors reference steps'
    Assert-Equal 2 ([regex]::Matches($validatePr, '(?m)^      uses: actions/checkout@v7$').Count) 'both PR jobs use actions/checkout@v7'
    Assert-Equal 2 ([regex]::Matches($validatePr, '(?m)^        dotnet-version: 10\.0\.x$').Count) 'both PR jobs pin .NET 10'
    Assert-Equal 2 ([regex]::Matches($validatePr, '(?m)^      run: \./\.github/release-tools/Resolve-Projects\.ps1$').Count) 'both PR jobs use the shared project resolver'
    Assert-Equal 1 ([regex]::Matches($validatePr, '(?m)^      run: \./scripts/check-crlf\.ps1$').Count) 'PR Check CRLF runs in the formatting job only'
    Assert-Match $prBuildJob '(?m)^      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:DeployToGame=false$' 'PR build matches reference'
    Assert-Match $prBuildJob '(?m)^      run: dotnet test \$env:SOLUTION -c Release --no-build$' 'PR test matches reference'
    Assert-Equal 'dotnet restore $env:SOLUTION|dotnet format $env:SOLUTION whitespace --verify-no-changes|dotnet format $env:SOLUTION style --severity warn --verify-no-changes' (@([regex]::Matches($prFormatJob, '(?m)^      run: (dotnet .+)$') | ForEach-Object { $_.Groups[1].Value }) -join '|') 'PR formatting keeps its restore and both reference verify commands'
    Assert-True ($validatePr -cnotmatch '(?m)^    needs:|id-token|secrets\.|:\s*write\b|NuGet/|upload-artifact|download-artifact') 'validate-pr jobs stay independent and read-only'

    Write-Host '[discord.yml treats absent, empty, and whitespace-only webhooks as blank]'
    $discord = Read-Workflow 'discord.yml'
    Assert-Match $discord '^name: Discord\n' 'Discord workflow keeps the reference name'
    Assert-Match $discord '(?m)^on:\n  release:\n    types: \[ published \]\n' 'Discord uses the reference release published trigger'
    Assert-Match $discord '(?ms)^permissions:\n  contents: read\n\njobs:\n  discord:\n    if: \$\{\{ !github\.event\.release\.draft && !github\.event\.release\.prerelease \}\}\n    runs-on: ubuntu-latest\n' 'Discord keeps the stable non-draft release condition'
    Assert-Match $discord '(?ms)^    env:\n      WEBHOOK_URL: \$\{\{ secrets\.WEBHOOK_URL \}\}\n' 'Discord exposes only the webhook secret to its job steps'
    Assert-Equal 'Check Webhook Configuration,Warn Missing Webhook,Notify Discord' (Get-StepNames $discord) 'Discord normalizes configuration before warning or notify'
    Assert-Match $discord '(?ms)- name: Check Webhook Configuration\n      id: webhook\n      shell: pwsh\n      run: \|\n' 'configuration step explicitly uses pwsh and a stable id'
    Assert-Match $discord '(?m)^      if: steps\.webhook\.outputs\.configured != ''true''$' 'warning runs whenever normalized configuration is not true'
    Assert-Match $discord '(?m)^      run: echo "::warning::WEBHOOK_URL is not set or blank; skipping the Discord notification\."$' 'blank or whitespace emits a visible warning'
    Assert-Match $discord '(?m)^      if: steps\.webhook\.outputs\.configured == ''true''$' 'notification runs only for normalized configured true'
    Assert-Match $discord '(?ms)^      uses: step-security/github-releases-to-discord@v1\.20\.0\n      with:\n        webhook_url: \$\{\{ secrets\.WEBHOOK_URL \}\}\n        footer_timestamp: true$' 'Discord delegates publication to the pinned EditorMode action with the webhook secret and footer timestamp'
    Assert-True ($discord -cnotmatch 'jq |curl |RELEASE_NAME|RELEASE_URL|allowed_mentions|--proto|checkout|setup-dotnet|NuGet/') 'Discord no longer contains the inline jq/curl delivery path or unrelated actions'
    Assert-Equal 1 ([regex]::Matches($discord, '(?m)^      uses: ').Count) 'Discord references exactly one action'
    Assert-True ($discord -cnotmatch '(?m)^      uses: (?!step-security/github-releases-to-discord@v1\.20\.0$)') 'Discord has no other action reference'
    $normalizeBlock = Get-RunBlock $discord 'Check Webhook Configuration'
    $guardMatches = [regex]::Matches($discord, "(?m)^      if: (?<condition>steps\.webhook\.outputs\.configured (?:==|!=) '[^']+')\r?$")
    if ($guardMatches.Count -ne 2) { throw 'Expected exactly the warning and notification webhook output guards.' }
    $warningGuard = $guardMatches[0].Groups['condition'].Value
    $notifyGuard = $guardMatches[1].Groups['condition'].Value
    $configCases = @(
        @{ Label = 'absent'; Value = $null; Expected = 'configured=false' },
        @{ Label = 'empty'; Value = ''; Expected = 'configured=false' },
        @{ Label = 'spaces'; Value = '   '; Expected = 'configured=false' },
        @{ Label = 'tabs and newlines'; Value = "`t`r`n"; Expected = 'configured=false' },
        @{ Label = 'nonblank webhook'; Value = 'https://example.invalid/hook'; Expected = 'configured=true' },
        @{ Label = 'webhook with surrounding spaces'; Value = '  https://example.invalid/hook  '; Expected = 'configured=true' }
    )
    foreach ($case in $configCases) {
        $outputFile = Join-Path $testTemp ('discord-output-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($outputFile, '', $script:utf8NoBom)
        Invoke-BlockWithEnvironment $normalizeBlock @{ WEBHOOK_URL = $case.Value; GITHUB_OUTPUT = $outputFile }
        Assert-Equal "$($case.Expected)`n" (([IO.File]::ReadAllText($outputFile)).Replace("`r`n", "`n")) "Discord normalization handles $($case.Label)"
        $actualOutput = ([IO.File]::ReadAllText($outputFile)).Replace("`r`n", "`n").TrimEnd("`n")
        $configured = ($case.Expected -eq 'configured=true')
        Assert-Equal (-not $configured) (Test-ConfiguredOutputGuard -Condition $warningGuard -ActualOutput $actualOutput) "Discord warning guard skips a request for $($case.Label)"
        Assert-Equal $configured (Test-ConfiguredOutputGuard -Condition $notifyGuard -ActualOutput $actualOutput) "Discord notification guard follows actual normalized output for $($case.Label)"
        Remove-Item -LiteralPath $outputFile
    }

    Write-Host '[release.yml mirrors constrained publication]'
    $release = Read-Workflow 'release.yml'
    Assert-Match $release '^name: Release\n' 'Release workflow keeps the reference name'
    Assert-Match $release '(?m)^on:\n  push:\n    tags:\n    - "v\[0-9\]\*"\n    - "\[0-9\]\*"\n' 'Release keeps the ASCII optional-v tag filters'
    Assert-Match $release '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n\nenv:\n  NUGET_USERNAME: \$\{\{ secrets\.NUGET_USERNAME \}\}\n' 'Release has read-only defaults and the optional username environment'
    Assert-Equal 'release' (@([regex]::Matches($release, '(?m)^  ([a-z0-9-]+):\n    runs-on: windows-latest$') | ForEach-Object { $_.Groups[1].Value }) -join ',') 'Release has only the one release job'
    $releaseJob = Get-JobBody $release 'release'
    Assert-Match $releaseJob '(?m)^    permissions:\n      contents: write\n      id-token: write\n' 'release job scopes contents and OIDC writes'
    Assert-Equal 'Checkout Repository,Setup .NET,Validate Tag,Verify Main Ancestor,Resolve Projects,Restore,Build,Test,Pack,Read Mod Identity,Require Release Artifacts,Create Or Update Draft Release,Warn Missing NuGet Username,NuGet Login,Push NuGet Package' (Get-StepNames $release) 'Release keeps published step names and order'
    Assert-Equal 3 ([regex]::Matches($release, '(?m)^      uses: ').Count) 'Release uses only checkout, setup-dotnet, and NuGet/login actions'
    Assert-Match $release '(?ms)- name: Checkout Repository\n      uses: actions/checkout@v7\n      with:\n        fetch-depth: 0\n' 'Release checks out full history'
    Assert-Equal 1 ([regex]::Matches($release, '(?m)^      id: nuget-login\n      uses: NuGet/login@v1\n      with:\n        user: \$\{\{ env\.NUGET_USERNAME \}\}\n').Count) 'Release retains NuGet/login@v1'
    Assert-Match $release '(?m)^      run: \./\.github/release-tools/Resolve-Projects\.ps1$' 'Release uses the shared resolver'
    Assert-Match $release '(?m)^      run: dotnet restore \$env:SOLUTION$' 'Release restores the solution'
    Assert-Match $release '(?m)^      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:Version=\$env:VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false$' 'Release keeps the release-only build inputs'
    Assert-Match $release '(?m)^      run: dotnet test \$env:SOLUTION -c Release --no-build$' 'Release tests the built host'
    Assert-Match $release '(?m)^      run: dotnet pack \$env:MOD_PROJECT -c Release --no-build --output publish/nuget -p:PackageVersion=\$env:VERSION$' 'Release explicitly packs the single nupkg'
    Assert-Match $release 'git fetch --no-tags origin main' 'Release fetches main ancestry'
    Assert-Match $release 'git merge-base --is-ancestor \$env:GITHUB_SHA origin/main' 'Release verifies main ancestry'
    Assert-Match $release '(?m)^      run: \./\.github/release-tools/Update-DraftRelease\.ps1$' 'Release delegates bounded draft operations to the focused helper'
    Assert-Match $release '(?m)^      run: \./\.github/release-tools/Publish-NuGetPackage\.ps1$' 'Release delegates observed push classification to the focused helper'
    Assert-Match $release '(?m)^      if: env\.NUGET_USERNAME == ''''$' 'Missing NuGet username keeps its optional gate'
    Assert-Match $release '(?m)^      if: env\.NUGET_USERNAME != ''''$' 'NuGet login and push keep their non-empty gate'
    Assert-True ($release -cnotmatch '--prerelease|release edit|release view|upload-artifact|Sync-DraftRelease|persist-credentials|IncludeSourceRevision|--force-english-output') 'Release contains no retired/API-incompatible publication path or duplicated push flags'
    Assert-True ($release -cnotmatch 'Blasphemous\.LevelFrameworkExtended') 'Release contains no sibling project name'
    $draftScript = Read-LfText (Join-Path $toolsDirectory 'Update-DraftRelease.ps1')
    $publishScript = Read-LfText (Join-Path $toolsDirectory 'Publish-NuGetPackage.ps1')
    Assert-Match $draftScript 'gh.*--clobber|--clobber' 'only the bounded helper performs the retained clobber upload'
    Assert-Match $publishScript "https://api\.nuget\.org/v3/index\.json" 'the push helper uses the fixed source'
    Assert-Match $publishScript '--skip-duplicate' 'the push helper retains skip-duplicate while inspecting observed output'

    Write-Host '[Validate Tag executes as written with lowercase ASCII SemVer]'
    $tagBlock = Get-RunBlock $release 'Validate Tag'
    $validTags = @(
        @{ Tag = '1.2.3'; Version = '1.2.3' },
        @{ Tag = 'v1.2.3'; Version = '1.2.3' },
        @{ Tag = '1.2.3-rc.1'; Version = '1.2.3-rc.1' },
        @{ Tag = '1.2.3-rc.1+build.7'; Version = '1.2.3-rc.1+build.7' },
        @{ Tag = 'v2.0.0+build.5'; Version = '2.0.0+build.5' },
        @{ Tag = '1.2.3-RC.1'; Version = '1.2.3-RC.1' },
        @{ Tag = 'v10.20.304+exp.sha.5114f85'; Version = '10.20.304+exp.sha.5114f85' }
    )
    foreach ($case in $validTags) {
        $envFile = Join-Path $testTemp ('github-env-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($envFile, '', $script:utf8NoBom)
        Invoke-BlockWithEnvironment $tagBlock @{ GITHUB_REF_NAME = $case.Tag; GITHUB_ENV = $envFile }
        $written = ([IO.File]::ReadAllText($envFile)).Replace("`r`n", "`n")
        Assert-Equal "VERSION=$($case.Version)`n" $written "Validate Tag writes only the version for $($case.Tag)"
        Remove-Item -LiteralPath $envFile
    }
    $badTags = @(
        '1.2', '01.2.3', '1.2.3-', '1.2.3+', 'vv1.2.3', ' 1.2.3', '1.2.3 ', '1.2.3-rc..1', '1.2.3+build..1',
        'V1.2.3', 'V1.2.3+build.5', '1.٢.3', '١.2.3', '1.2.٣', 'v1.2.3-rc.٢'
    )
    foreach ($badTag in $badTags) {
        $envFile = Join-Path $testTemp ('github-env-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($envFile, '', $script:utf8NoBom)
        $errorRecord = Assert-Throws { Invoke-BlockWithEnvironment $tagBlock @{ GITHUB_REF_NAME = $badTag; GITHUB_ENV = $envFile } } ([regex]::Escape("Tag '$badTag' is not valid SemVer 2.0.0 with an optional lowercase v.")) "Validate Tag rejects literal tag '$badTag'"
        Assert-Equal 0 ([IO.File]::ReadAllText($envFile)).Length "Validate Tag writes no version for rejected tag '$badTag'"
        Remove-Item -LiteralPath $envFile
    }

    Write-Host '[Read Mod Identity executes as written against CustomSettings.csproj]'
    $identityBlock = Get-RunBlock $release 'Read Mod Identity'
    $identityEnvFile = Join-Path $testTemp 'identity-github-env'
    [IO.File]::WriteAllText($identityEnvFile, '', $script:utf8NoBom)
    Invoke-BlockWithEnvironment $identityBlock @{ MOD_PROJECT = $projectFile; GITHUB_ENV = $identityEnvFile }
    $identity = ([IO.File]::ReadAllText($identityEnvFile)).Replace("`r`n", "`n")
    Assert-Equal "MOD_TITLE=Custom Settings`nMOD_TARGET_NAME=CustomSettings`n" $identity 'Read Mod Identity resolves the real project title and target name'
} finally {
    if (Test-Path -LiteralPath $testTemp) { Remove-Item -LiteralPath $testTemp -Recurse -Force }
}

Complete-Suite 'WorkflowContractTests'
