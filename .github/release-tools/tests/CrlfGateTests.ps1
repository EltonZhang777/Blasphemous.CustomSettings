#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$checkCrlfScript = Join-Path $repositoryRoot 'scripts/check-crlf.ps1'
$pwshPath = (Get-Process -Id $PID).Path
$testTemp = Join-Path ([IO.Path]::GetTempPath()) ('dsh-crlf-gate-tests-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTemp)

function Invoke-CheckCrlf {
    param([Parameter(Mandatory)][string]$Root)
    Push-Location -LiteralPath $Root
    try {
        $output = (& $pwshPath -NoLogo -NoProfile -NonInteractive -File $checkCrlfScript 2>&1 | Out-String)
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

try {
    Write-Host '[raw-byte CRLF gate against tracked C# files]'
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
} finally {
    if (Test-Path -LiteralPath $testTemp) { Remove-Item -LiteralPath $testTemp -Recurse -Force }
}

$global:LASTEXITCODE = 0
Complete-Suite 'CrlfGateTests'
