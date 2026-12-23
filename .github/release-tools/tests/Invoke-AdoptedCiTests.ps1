#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$workflowDirectory = Join-Path $repositoryRoot '.github/workflows'
$checkCrlfScript = Join-Path $repositoryRoot 'scripts/check-crlf.ps1'
$projectFile = Join-Path $repositoryRoot 'Blasphemous.CustomSettings/Blasphemous.CustomSettings.csproj'
$pwshPath = (Get-Process -Id $PID).Path
$utf8NoBom = [Text.UTF8Encoding]::new($false)
$script:assertions = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
    $script:assertions++
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if (-not [object]::Equals($Expected, $Actual)) {
        throw "Assertion failed: $Message. Expected <$Expected>, actual <$Actual>."
    }
    $script:assertions++
}

function Assert-Match {
    param([string]$Actual, [string]$Pattern, [string]$Message)
    if ($Actual -cnotmatch $Pattern) {
        throw "Assertion failed: $Message. `n$Actual`ndid not match /$Pattern/."
    }
    $script:assertions++
}

function Read-Workflow {
    param([Parameter(Mandatory)][string]$Name)
    $path = Join-Path $workflowDirectory $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing workflow: $Name" }
    return ([IO.File]::ReadAllText($path)).Replace("`r`n", "`n")
}

function Get-StepNames {
    param([Parameter(Mandatory)][string]$Text)
    $names = [Collections.Generic.List[string]]::new()
    foreach ($line in ($Text -split "`n")) {
        if ($line -cmatch '^    - name: (.+)$') { [void]$names.Add($Matches[1]) }
    }
    return ($names -join ',')
}

function Get-JobBody {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$JobName)
    $pattern = '(?ms)^  ' + [regex]::Escape($JobName) + ':\n(?<body>.*?)(?=^  [a-z0-9-]+:\n|\z)'
    $match = [regex]::Match($Text, $pattern)
    if (-not $match.Success) { throw "Could not locate job '$JobName'." }
    return $match.Groups['body'].Value
}

function Get-RunBlock {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$StepName)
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
        if ($line -cmatch '^        (.*)$') {
            [void]$block.Add($Matches[1])
            continue
        }
        if ($line -eq '') { [void]$block.Add(''); continue }
        break
    }
    if (-not $collecting) { throw "Could not locate the run block for step '$StepName'." }
    return ($block -join "`n")
}

function Invoke-WorkflowBlock {
    param(
        [Parameter(Mandatory)][string]$Block,
        [Parameter(Mandatory)][hashtable]$EnvironmentValues
    )
    $saved = @{}
    foreach ($name in $EnvironmentValues.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, [string]$EnvironmentValues[$name], 'Process')
    }
    try {
        & ([scriptblock]::Create($Block))
    } finally {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
        }
    }
}

function Invoke-CheckCrlf {
    param([Parameter(Mandatory)][string]$Root)
    Push-Location -LiteralPath $Root
    try {
        $output = & $pwshPath -NoLogo -NoProfile -NonInteractive -File $checkCrlfScript | Out-String
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function New-CrlfFixture {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][hashtable]$Files,
        [Parameter(Mandatory)][string]$Parent
    )
    $root = Join-Path $Parent $Name
    [void][IO.Directory]::CreateDirectory($root)
    & git -C $root init --quiet
    if ($LASTEXITCODE -ne 0) { throw "git init failed for $Name." }
    foreach ($relativePath in $Files.Keys) {
        $path = Join-Path $root $relativePath
        $parentDirectory = Split-Path -Parent $path
        if (-not [IO.Directory]::Exists($parentDirectory)) {
            [void][IO.Directory]::CreateDirectory($parentDirectory)
        }
        [IO.File]::WriteAllBytes($path, [byte[]]$Files[$relativePath])
    }
    $tracked = @($Files.Keys)
    & git -C $root add -- @tracked
    if ($LASTEXITCODE -ne 0) { throw "git add failed for $Name." }
    return $root
}

$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-adopted-ci-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)

try {
    Write-Host '[Workflow inventory]'
    $workflowNames = @(Get-ChildItem -LiteralPath $workflowDirectory -File | Sort-Object Name | ForEach-Object Name)
    Assert-Equal 'build.yml,discord.yml,release.yml,validate-pr.yml' ($workflowNames -join ',') 'only the four reference workflow filenames remain'
    foreach ($retired in @('validation.yml', 'release-notification.yml')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $workflowDirectory $retired))) "retired workflow $retired is absent"
    }
    $runtimeHelpers = @(Get-ChildItem -LiteralPath (Join-Path $repositoryRoot '.github/release-tools') -Filter '*.ps1' -File)
    Assert-Equal 0 $runtimeHelpers.Count 'bespoke release helpers replaced by the reference workflow are removed'
    Assert-True (Test-Path -LiteralPath $checkCrlfScript -PathType Leaf) 'the reference Check CRLF command resolves to scripts/check-crlf.ps1'

    Write-Host '[build.yml mirrors Build]'
    $build = Read-Workflow 'build.yml'
    Assert-Match $build '^name: Build\n' 'Build workflow keeps the reference name'
    Assert-Match $build '(?m)^on:\n  push:\n    branches: \[ "main" \]\n' 'Build runs on pushes to main'
    Assert-Match $build '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n' 'Build has read-only permissions and pwsh defaults'
    Assert-Match $build '(?ms)^jobs:\n  validate:\n    runs-on: windows-latest\n' 'Build has the reference validate job on windows-latest'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Check CRLF,Restore,Build,Test,Format Whitespace,Format Style' (Get-StepNames $build) 'Build keeps the reference step names and order'
    Assert-Match $build '(?ms)- name: Checkout Repository\n      uses: actions/checkout@v7\n\n    - name: Setup \.NET\n      uses: actions/setup-dotnet@v6\n      with:\n        dotnet-version: 10\.0\.x\n' 'Build uses the reference action versions and SDK family'
    Assert-Match $build '-Path Blasphemous\.CustomSettings -Filter \*\.csproj -File' 'Build discovers the CustomSettings Mod project'
    Assert-Match $build '(?m)^      run: \./scripts/check-crlf\.ps1$' 'Build invokes the reference Check CRLF command'
    foreach ($command in @(
        '      run: dotnet restore \$env:SOLUTION',
        '      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:DeployToGame=false',
        '      run: dotnet test \$env:SOLUTION -c Release --no-build',
        '      run: dotnet format \$env:SOLUTION whitespace --verify-no-changes',
        '      run: dotnet format \$env:SOLUTION style --severity warn --verify-no-changes'
    )) {
        Assert-Match $build "(?m)^$command$" "Build keeps reference command $command"
    }
    Assert-True ($build -cnotmatch 'id-token|secrets\.|:\s*write\b|NuGet/|upload-artifact|download-artifact|IncludeSourceRevision') 'Build remains read-only and has no non-reference release additions'
    Assert-True ($build -cnotmatch 'Blasphemous\.LevelFrameworkExtended') 'Build contains no sibling project name'

    Write-Host '[validate-pr.yml mirrors Validate PR]'
    $validatePr = Read-Workflow 'validate-pr.yml'
    Assert-Match $validatePr '^name: Validate PR\n' 'PR workflow keeps the reference name'
    Assert-Match $validatePr '(?m)^on:\n  pull_request:\n    types: \[opened, synchronize, reopened\]\n' 'Validate PR keeps the reference pull_request activity types'
    Assert-Match $validatePr '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n' 'Validate PR has read-only permissions and pwsh defaults'
    $buildTestJob = Get-JobBody $validatePr 'build-and-test'
    $formattingJob = Get-JobBody $validatePr 'formatting'
    Assert-Match $buildTestJob '^    runs-on: windows-latest\n' 'build-and-test runs on windows-latest'
    Assert-Match $formattingJob '^    runs-on: windows-latest\n' 'formatting runs on windows-latest'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Restore,Build,Test' (Get-StepNames $buildTestJob) 'build-and-test mirrors reference steps'
    Assert-Equal 'Checkout Repository,Setup .NET,Resolve Projects,Check CRLF,Restore,Format Whitespace,Format Style' (Get-StepNames $formattingJob) 'formatting mirrors reference steps'
    Assert-Equal 2 ([regex]::Matches($validatePr, '(?m)^      uses: actions/checkout@v7$').Count) 'both PR jobs use actions/checkout@v7'
    Assert-Equal 2 ([regex]::Matches($validatePr, '(?m)^        dotnet-version: 10\.0\.x$').Count) 'both PR jobs pin .NET 10'
    Assert-Equal 2 ([regex]::Matches($validatePr, '-Path Blasphemous\.CustomSettings -Filter \*\.csproj -File').Count) 'both PR jobs discover the CustomSettings project'
    Assert-Equal 1 ([regex]::Matches($validatePr, '(?m)^      run: \./scripts/check-crlf\.ps1$').Count) 'Check CRLF runs in the formatting job only'
    Assert-Match $buildTestJob '(?m)^      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:DeployToGame=false$' 'PR build matches reference'
    Assert-Match $buildTestJob '(?m)^      run: dotnet test \$env:SOLUTION -c Release --no-build$' 'PR test matches reference'
    $formattingCommands = @([regex]::Matches($formattingJob, '(?m)^      run: (dotnet format .+)$') | ForEach-Object { $_.Groups[1].Value })
    Assert-Equal 'dotnet format $env:SOLUTION whitespace --verify-no-changes|dotnet format $env:SOLUTION style --severity warn --verify-no-changes' ($formattingCommands -join '|') 'formatting job keeps both reference verify commands'
    Assert-True ($validatePr -cnotmatch '(?m)^    needs:|id-token|secrets\.|:\s*write\b|NuGet/|upload-artifact|download-artifact') 'validate-pr jobs stay independent and read-only'

    Write-Host '[discord.yml mirrors Discord]'
    $discord = Read-Workflow 'discord.yml'
    Assert-Match $discord '^name: Discord\n' 'Discord workflow keeps the reference name'
    Assert-Match $discord '(?m)^on:\n  release:\n    types: \[ published \]\n' 'Discord uses the reference release published trigger'
    Assert-Match $discord '(?ms)^permissions:\n  contents: read\n\njobs:\n  discord:\n    if: \$\{\{ !github\.event\.release\.draft && !github\.event\.release\.prerelease \}\}\n    runs-on: ubuntu-latest\n' 'Discord keeps the stable non-draft release condition and ubuntu runner'
    Assert-Match $discord '(?ms)^    env:\n      WEBHOOK_URL: \$\{\{ secrets\.WEBHOOK_URL \}\}\n      RELEASE_NAME: \$\{\{ github\.event\.release\.name \}\}\n      RELEASE_URL: \$\{\{ github\.event\.release\.html_url \}\}\n' 'Discord exposes only the reference job environment'
    Assert-Equal 'Warn Missing Webhook,Notify Discord' (Get-StepNames $discord) 'Discord keeps the reference step names'
    Assert-Match $discord '(?m)^      if: env\.WEBHOOK_URL == ''''$' 'missing webhook step tests the reference empty-string condition'
    Assert-Match $discord '(?m)^      run: echo "::warning::WEBHOOK_URL is not set; skipping the Discord notification\."$' 'missing webhook uses the reference warning'
    Assert-Match $discord '(?m)^      if: env\.WEBHOOK_URL != ''''$' 'notification step tests the reference non-empty condition'
    Assert-Match $discord '(?m)^        payload=\$\(jq -n --arg content "Release published: \$RELEASE_NAME - \$RELEASE_URL" ''\{content: \$content\}''\)$' 'Discord builds the reference jq payload'
    Assert-Match $discord '(?ms)^        curl --silent --show-error --fail-with-body \\\n          -H "Content-Type: application/json" \\\n          -d "\$payload" \\\n          "\$WEBHOOK_URL"\n' 'Discord sends the reference curl request'
    Assert-True ($discord -cnotmatch 'uses:|actions/|checkout|setup-dotnet|allowed_mentions|--proto|jq -n --arg content.*\\n') 'Discord uses only the PR runner commands, with no invented action or old payload fields'

    Write-Host '[release.yml mirrors Release]'
    $release = Read-Workflow 'release.yml'
    Assert-Match $release '^name: Release\n' 'Release workflow keeps the reference name'
    Assert-Match $release '(?m)^on:\n  push:\n    tags:\n    - "v\[0-9\]\*"\n    - "\[0-9\]\*"\n' 'Release keeps the two reference tag filters'
    Assert-Match $release '(?ms)^permissions:\n  contents: read\n\ndefaults:\n  run:\n    shell: pwsh\n\nenv:\n  NUGET_USERNAME: \$\{\{ secrets\.NUGET_USERNAME \}\}\n' 'Release has the reference defaults and workflow NuGet username environment'
    Assert-Equal 'release' (@([regex]::Matches($release, '(?m)^  ([a-z0-9-]+):\n    runs-on: windows-latest$') | ForEach-Object { $_.Groups[1].Value }) -join ',') 'Release has only the reference single release job'
    $releaseJob = Get-JobBody $release 'release'
    Assert-Match $releaseJob '(?m)^    permissions:\n      contents: write\n      id-token: write\n' 'release job scopes contents and OIDC write permissions'
    Assert-Equal 'Checkout Repository,Setup .NET,Validate Tag,Verify Main Ancestor,Resolve Projects,Restore,Build,Test,Pack,Read Mod Identity,Require Release Artifacts,Create Or Update Draft Release,Warn Missing NuGet Username,NuGet Login,Push NuGet Package' (Get-StepNames $release) 'Release keeps the reference step names and order'
    Assert-Equal 3 ([regex]::Matches($release, '(?m)^      uses: ').Count) 'Release uses exactly the three reference actions'
    Assert-Match $release '(?ms)- name: Checkout Repository\n      uses: actions/checkout@v7\n      with:\n        fetch-depth: 0\n' 'Release checks out full history with the reference action'
    Assert-Equal 1 ([regex]::Matches($release, '(?m)^      id: nuget-login\n      uses: NuGet/login@v1\n      with:\n        user: \$\{\{ env\.NUGET_USERNAME \}\}\n').Count) 'Release uses the reference NuGet/login OIDC action'
    Assert-Match $releaseJob '-Path Blasphemous\.CustomSettings -Filter \*\.csproj -File' 'Release discovers the CustomSettings Mod project'
    Assert-Match $release '(?m)^      run: dotnet restore \$env:SOLUTION$' 'Release restores the solution'
    Assert-Match $release '(?m)^      run: dotnet build \$env:SOLUTION -c Release --no-restore -p:Version=\$env:VERSION -p:GeneratePackageOnBuild=false -p:DeployToGame=false$' 'Release keeps the reference release build'
    Assert-Match $release '(?m)^      run: dotnet test \$env:SOLUTION -c Release --no-build$' 'Release tests the built output'
    Assert-Match $release '(?m)^      run: dotnet pack \$env:MOD_PROJECT -c Release --no-build --output publish/nuget -p:PackageVersion=\$env:VERSION$' 'Release keeps the reference explicit pack'
    Assert-Match $release 'git fetch --no-tags origin main' 'Release fetches main ancestry in the reference way'
    Assert-Match $release 'git merge-base --is-ancestor \$env:GITHUB_SHA origin/main' 'Release checks the tag commit ancestry in the reference way'
    Assert-Match $release 'gh release view \$env:GITHUB_REF_NAME --json isDraft --jq ''\.isDraft''' 'Release reads draft state through the reference gh call'
    Assert-Match $release "'release', 'edit', \`$env:GITHUB_REF_NAME, '--draft', '--title', \`$title, '--notes', 'Draft release for tag\.'" 'Release edits an existing draft with the reference arguments'
    Assert-Match $release "'release', 'create', \`$env:GITHUB_REF_NAME, '--draft', '--title', \`$title, '--notes', 'Draft release for tag\.'" 'Release creates a draft with the reference arguments'
    Assert-Match $release '(?m)^        if \(\$env:PRERELEASE -eq ''true''\) \{ \$ghArgs \+= ''--prerelease'' \}$' 'Release marks prerelease tags through the reference flag'
    Assert-Match $release '(?m)^        gh release upload \$env:GITHUB_REF_NAME \$env:ZIP_PATH --clobber$' 'Release uploads only the runtime ZIP as in the reference'
    Assert-Match $release '(?m)^      run: dotnet nuget push \$env:NUPKG_PATH --api-key \$env:NUGET_API_KEY --source https://api\.nuget\.org/v3/index\.json --skip-duplicate$' 'Release pushes with the reference native NuGet command'
    Assert-Match $release '(?m)^      if: env\.NUGET_USERNAME == ''''$' 'Missing NuGet username uses the reference empty-string condition'
    Assert-Match $release '(?m)^      if: env\.NUGET_USERNAME != ''''$' 'NuGet login and push use the reference non-empty condition'
    Assert-True ($release -cnotmatch 'upload-artifact|download-artifact|prepare-draft|publish-nuget|release-tools|Test-Release|Sync-DraftRelease|persist-credentials|IncludeSourceRevision|--force-english-output') 'Release contains none of the superseded bespoke publication machinery'
    Assert-True ($release -cnotmatch 'Blasphemous\.LevelFrameworkExtended') 'Release contains no sibling project name'

    Write-Host '[Validate Tag executes as written]'
    $tagBlock = Get-RunBlock $release 'Validate Tag'
    $validTags = @(
        @{ Tag = '1.2.3'; Version = '1.2.3'; Prerelease = 'false' },
        @{ Tag = 'v1.2.3'; Version = '1.2.3'; Prerelease = 'false' },
        @{ Tag = '1.2.3-rc.1'; Version = '1.2.3-rc.1'; Prerelease = 'true' },
        @{ Tag = '1.2.3-rc.1+build.7'; Version = '1.2.3-rc.1+build.7'; Prerelease = 'true' },
        @{ Tag = 'v2.0.0+build.5'; Version = '2.0.0+build.5'; Prerelease = 'false' }
    )
    foreach ($case in $validTags) {
        $envFile = Join-Path $testTemp ('github-env-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($envFile, '', $utf8NoBom)
        Invoke-WorkflowBlock $tagBlock @{ GITHUB_REF_NAME = $case.Tag; GITHUB_ENV = $envFile }
        $written = ([IO.File]::ReadAllText($envFile)).Replace("`r`n", "`n").TrimEnd("`n")
        Assert-Equal "VERSION=$($case.Version)`nPRERELEASE=$($case.Prerelease)" $written "Validate Tag derives version and prerelease state for $($case.Tag)"
        Remove-Item -LiteralPath $envFile
    }
    foreach ($badTag in @('1.2', '01.2.3', '1.2.3-', '1.2.3+', 'vv1.2.3', ' 1.2.3', '1.2.3 ', '1.2.3-rc..1', '1.2.3+build..1')) {
        $envFile = Join-Path $testTemp ('github-env-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($envFile, '', $utf8NoBom)
        $message = $null
        try {
            Invoke-WorkflowBlock $tagBlock @{ GITHUB_REF_NAME = $badTag; GITHUB_ENV = $envFile }
        } catch {
            $message = $_.Exception.Message
        }
        Assert-Equal "Tag '$badTag' is not valid SemVer 2.0.0." $message "Validate Tag rejects malformed literal tag '$badTag'"
        Remove-Item -LiteralPath $envFile
    }

    Write-Host '[Read Mod Identity executes as written against CustomSettings.csproj]'
    $identityBlock = Get-RunBlock $release 'Read Mod Identity'
    $identityEnvFile = Join-Path $testTemp 'identity-github-env'
    [IO.File]::WriteAllText($identityEnvFile, '', $utf8NoBom)
    Invoke-WorkflowBlock $identityBlock @{ MOD_PROJECT = $projectFile; GITHUB_ENV = $identityEnvFile }
    $identity = ([IO.File]::ReadAllText($identityEnvFile)).Replace("`r`n", "`n").TrimEnd("`n")
    Assert-Equal "MOD_TITLE=Custom Settings`nMOD_TARGET_NAME=CustomSettings" $identity 'Read Mod Identity resolves the real project title and target name'

    Write-Host '[scripts/check-crlf.ps1 raw-byte contract]'
    $validCs = [Text.Encoding]::UTF8.GetBytes("class Good {`r`n}`r`n")
    $passFixture = New-CrlfFixture -Name 'pass' -Parent $testTemp -Files @{
        'Blasphemous.CustomSettings/ModEntry.cs' = [byte[]]::new(0)
        'Blasphemous.CustomSettings/OtherEmpty.cs' = [byte[]]::new(0)
        'Blasphemous.CustomSettings/Good.cs' = $validCs
        'README.txt' = [Text.Encoding]::UTF8.GetBytes("not C#`n")
    }
    $pass = Invoke-CheckCrlf $passFixture
    Assert-Equal 0 $pass.ExitCode 'valid CRLF C# and the explicit zero-byte ModEntry exemption pass'
    Assert-Match $pass.Output 'Exempt zero-byte tracked C# file: Blasphemous\.CustomSettings/ModEntry\.cs' 'the zero-byte ModEntry.cs exemption is reported by name'
    Assert-Match $pass.Output 'Skipped zero-byte tracked C# file \(the newline contract applies to non-empty files\): Blasphemous\.CustomSettings/OtherEmpty\.cs' 'other zero-byte C# is reported as skipped, not as checked'
    Assert-Match $pass.Output 'Tracked C# newline contract passed: 1 non-empty file\(s\) use CRLF with a final newline; 1 explicit zero-byte ModEntry\.cs exemption\(s\); 1 other zero-byte file\(s\) skipped\.' 'pass summary counts only the non-empty file as checked'

    $badCases = @(
        @{ Name = 'bare-lf'; Path = 'Bad/OnlyLf.cs'; Bytes = [Text.Encoding]::UTF8.GetBytes("class Bad {`n}`n"); Pattern = '::error::Bad/OnlyLf\.cs: 2 bare LF line ending\(s\); missing final CRLF newline'; Label = 'bare LF and missing final CRLF' },
        @{ Name = 'missing-final'; Path = 'Bad/NoFinal.cs'; Bytes = [Text.Encoding]::UTF8.GetBytes("class NoFinal {`r`n}"); Pattern = '::error::Bad/NoFinal\.cs: missing final CRLF newline'; Label = 'missing final CRLF' },
        @{ Name = 'bare-cr'; Path = 'Bad/BareCr.cs'; Bytes = [Text.Encoding]::UTF8.GetBytes("class BareCr {`r}`r`n"); Pattern = '::error::Bad/BareCr\.cs: 1 bare CR line ending\(s\)'; Label = 'bare CR' }
    )
    foreach ($case in $badCases) {
        $fixture = New-CrlfFixture -Name $case.Name -Parent $testTemp -Files @{
            'Blasphemous.CustomSettings/ModEntry.cs' = [byte[]]::new(0)
            $case.Path = $case.Bytes
        }
        $result = Invoke-CheckCrlf $fixture
        Assert-Equal 1 $result.ExitCode "raw-byte gate fails for $($case.Label)"
        Assert-Match $result.Output $case.Pattern "raw-byte gate reports $($case.Label) with its path"
        Assert-Match $result.Output 'Tracked C# newline contract failed with 1 violation\(s\)\.' "raw-byte gate fails with one violation for $($case.Label)"
    }

    Write-Host "PASS: $script:assertions assertions."
} finally {
    if (Test-Path -LiteralPath $testTemp) {
        Remove-Item -LiteralPath $testTemp -Recurse -Force
    }
}
