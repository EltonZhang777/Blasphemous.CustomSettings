#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($env:GITHUB_ENV)) {
    throw 'GITHUB_ENV is required to export the resolved project paths.'
}

$solutions = @(Get-ChildItem -Path . -Filter '*.sln' -File)
if ($solutions.Count -ne 1) {
    throw "Expected exactly one root solution; found $($solutions.Count)."
}
$modProjects = @(Get-ChildItem -Path 'Blasphemous.CustomSettings' -Filter '*.csproj' -File)
if ($modProjects.Count -ne 1) {
    throw "Expected exactly one Mod project; found $($modProjects.Count)."
}

"SOLUTION=$($solutions[0].FullName)" >> $env:GITHUB_ENV
"MOD_PROJECT=$($modProjects[0].FullName)" >> $env:GITHUB_ENV
