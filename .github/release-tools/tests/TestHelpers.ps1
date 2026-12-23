#requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:assertions = 0
$script:utf8NoBom = [Text.UTF8Encoding]::new($false)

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

function Assert-Throws {
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [Parameter(Mandatory)][string]$Pattern,
        [Parameter(Mandatory)][string]$Message
    )
    $caught = $null
    try { & $Action } catch { $caught = $_ }
    Assert-True ($null -ne $caught) "$Message (expected an exception)"
    if ($null -eq $caught) { return }
    Assert-True ($caught.Exception.Message -cmatch $Pattern) "${Message}: error '$($caught.Exception.Message)' did not match /$Pattern/"
}

function Invoke-WithEnvironment {
    param(
        [Parameter(Mandatory)][hashtable]$Values,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    $saved = @{}
    foreach ($name in $Values.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $(if ($null -eq $Values[$name]) { $null } else { [string]$Values[$name] }), 'Process')
    }
    try {
        & $Action
    } finally {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
        }
    }
}

function Invoke-BlockWithEnvironment {
    param(
        [Parameter(Mandatory)][string]$Block,
        [Parameter(Mandatory)][hashtable]$EnvironmentValues
    )
    Invoke-WithEnvironment $EnvironmentValues { & ([scriptblock]::Create($Block)) }
}

function Read-LfText {
    param([Parameter(Mandatory)][string]$Path)
    return ([IO.File]::ReadAllText($Path)).Replace("`r`n", "`n")
}

function Complete-Suite {
    param([Parameter(Mandatory)][string]$Name)
    Write-Host "PASS: $Name ($script:assertions assertions)."
}
