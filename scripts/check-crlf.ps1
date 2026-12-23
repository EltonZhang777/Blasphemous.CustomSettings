#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Raw-byte newline gate for tracked C#. Run from the repository root.
$repoRoot = (Get-Location).Path
$trackedOutput = & git -c core.quotepath=false ls-files -z
if ($LASTEXITCODE -ne 0) {
    throw "git ls-files failed with exit code $LASTEXITCODE."
}

$trackedPaths = @(
    ([string]($trackedOutput -join "`0")).Split([char]0, [System.StringSplitOptions]::RemoveEmptyEntries)
)
$trackedCSharp = @($trackedPaths | Where-Object {
    [System.StringComparer]::OrdinalIgnoreCase.Equals([System.IO.Path]::GetExtension($_), '.cs')
})
if ($trackedCSharp.Count -eq 0) {
    throw 'No tracked C# files were found to validate.'
}

$emptyExemption = 'Blasphemous.CustomSettings/ModEntry.cs'
$violations = [System.Collections.Generic.List[string]]::new()
$checkedCount = 0
$emptyExemptCount = 0
$otherEmptyCount = 0

foreach ($relativePath in $trackedCSharp) {
    $fullPath = Join-Path -Path $repoRoot -ChildPath $relativePath
    if (-not [System.IO.File]::Exists($fullPath)) {
        $violations.Add("${relativePath}: tracked file is missing from the workspace")
        continue
    }

    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
    if ($bytes.Length -eq 0) {
        if ($relativePath -ceq $emptyExemption) {
            $emptyExemptCount += 1
            Write-Output "Exempt zero-byte tracked C# file: $relativePath"
            continue
        }
        $otherEmptyCount += 1
        Write-Output "Skipped zero-byte tracked C# file (the newline contract applies to non-empty files): $relativePath"
        continue
    }

    $checkedCount += 1
    $bareLf = 0
    $bareCr = 0
    for ($index = 0; $index -lt $bytes.Length; $index++) {
        if ($bytes[$index] -eq 10 -and ($index -eq 0 -or $bytes[$index - 1] -ne 13)) {
            $bareLf += 1
        }
        if ($bytes[$index] -eq 13 -and ($index + 1 -ge $bytes.Length -or $bytes[$index + 1] -ne 10)) {
            $bareCr += 1
        }
    }

    $reasons = [System.Collections.Generic.List[string]]::new()
    if ($bareLf -gt 0) {
        $reasons.Add("$bareLf bare LF line ending(s)")
    }
    if ($bareCr -gt 0) {
        $reasons.Add("$bareCr bare CR line ending(s)")
    }
    $hasFinalCrlf = $bytes.Length -ge 2 -and $bytes[$bytes.Length - 2] -eq 13 -and $bytes[$bytes.Length - 1] -eq 10
    if (-not $hasFinalCrlf) {
        $reasons.Add('missing final CRLF newline')
    }

    if ($reasons.Count -gt 0) {
        $violations.Add("${relativePath}: $($reasons -join '; ')")
    }
}

if ($violations.Count -gt 0) {
    foreach ($violation in $violations) {
        Write-Output "::error::$violation"
    }
    Write-Output "Tracked C# newline contract failed with $($violations.Count) violation(s)."
    exit 1
}

Write-Output "Tracked C# newline contract passed: $checkedCount non-empty file(s) use CRLF with a final newline; $emptyExemptCount explicit zero-byte ModEntry.cs exemption(s); $otherEmptyCount other zero-byte file(s) skipped."
