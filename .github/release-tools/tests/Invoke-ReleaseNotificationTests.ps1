#requires -Version 7.2

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RepositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$script:WorkflowPath = Join-Path $script:RepositoryRoot '.github/workflows/release-notification.yml'
$script:ExpectedEligibility = "github.event_name=='release'&&github.event.action=='published'&&github.event.release.draft==false&&github.event.release.prerelease==false"
$script:SyntheticWebhook = 'https://discord.com/api/webhooks/123456789012345678/SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a'
$script:SyntheticToken = 'SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a'
$script:ReleaseBodyCanary = 'UNTRUSTED_RELEASE_BODY_CANARY_must_never_be_sent'
$script:PassedTests = [Collections.Generic.List[string]]::new()
$script:FailedTests = [Collections.Generic.List[string]]::new()
$script:FakeCurl = [pscustomobject]@{
    Calls        = [Collections.Generic.List[object]]::new()
    ExitCode     = 0
    StatusOutput = '204'
    ThrowMessage = $null
    ErrorOutput  = $null
}

# Deliberately named curl.exe so it shadows the real executable for the extracted
# workflow script. It records every invocation and reads any payload file at the
# moment the real curl would have sent it. No process is started and no network
# request can leave this test.
function curl.exe {
    $stdinText = (@($input) -join "`n")
    $arguments = @($args | ForEach-Object { [string]$_ })
    $payloadPath = $null
    $payload = $null
    for ($index = 0; $index -lt $arguments.Count - 1; $index++) {
        if ($arguments[$index] -ceq '--data-binary') {
            $dataArgument = $arguments[$index + 1]
            if ($dataArgument.StartsWith('@')) {
                $payloadPath = $dataArgument.Substring(1)
                if (Test-Path -LiteralPath $payloadPath -PathType Leaf) {
                    $payload = [IO.File]::ReadAllText($payloadPath)
                }
            }
        }
    }

    $script:FakeCurl.Calls.Add([pscustomobject]@{
        Arguments = $arguments
        Stdin     = $stdinText
        PayloadPath = $payloadPath
        Payload   = $payload
    })

    if ($null -ne $script:FakeCurl.ErrorOutput) {
        Write-Error -Message ([string]$script:FakeCurl.ErrorOutput) -ErrorAction Continue
    }
    if ($null -ne $script:FakeCurl.ThrowMessage) {
        throw [string]$script:FakeCurl.ThrowMessage
    }

    $global:LASTEXITCODE = [int]$script:FakeCurl.ExitCode
    if ($null -ne $script:FakeCurl.StatusOutput) {
        Write-Output ([string]$script:FakeCurl.StatusOutput)
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "ASSERTION FAILED: $Message"
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -cne $Actual) {
        throw "ASSERTION FAILED: $Message (expected '$Expected', got '$Actual')"
    }
}

function Assert-SequenceEqual {
    param([object[]]$Expected, [object[]]$Actual, [string]$Message)
    $expectedItems = @($Expected)
    $actualItems = @($Actual)
    if ($expectedItems.Count -ne $actualItems.Count) {
        throw "ASSERTION FAILED: $Message (expected $($expectedItems.Count) items, got $($actualItems.Count))"
    }
    for ($index = 0; $index -lt $expectedItems.Count; $index++) {
        if ([string]$expectedItems[$index] -cne [string]$actualItems[$index]) {
            throw "ASSERTION FAILED: $Message (item $index expected '$($expectedItems[$index])', got '$($actualItems[$index])')"
        }
    }
}

function Assert-Contains {
    param([string]$Text, [string]$Needle, [string]$Message)
    if (-not $Text.Contains($Needle, [StringComparison]::OrdinalIgnoreCase)) {
        throw "ASSERTION FAILED: $Message (missing '$Needle')"
    }
}

function Assert-NotContains {
    param([string]$Text, [string]$Needle, [string]$Message)
    if ($Text.Contains($Needle, [StringComparison]::OrdinalIgnoreCase)) {
        throw "ASSERTION FAILED: $Message (unexpected '$Needle')"
    }
}

function Get-WorkflowText {
    if (-not (Test-Path -LiteralPath $script:WorkflowPath -PathType Leaf)) {
        throw "Notification workflow is missing at $($script:WorkflowPath)"
    }
    return ([IO.File]::ReadAllText($script:WorkflowPath) -replace "`r`n", "`n")
}

function Find-SingleLineIndex {
    param([string[]]$Lines, [string]$Pattern)
    $found = @(for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -cmatch $Pattern) {
            $index
        }
    })
    if ($found.Count -ne 1) {
        throw "ASSERTION FAILED: expected exactly one workflow line matching '$Pattern', found $($found.Count)"
    }
    return [int]$found[0]
}

function Get-IndentedBlock {
    param([string[]]$Lines, [int]$HeaderIndex, [int]$HeaderIndent)
    $block = [Collections.Generic.List[string]]::new()
    for ($index = $HeaderIndex + 1; $index -lt $Lines.Count; $index++) {
        $line = $Lines[$index]
        if ($line -match '^\s*$') {
            $block.Add('')
            continue
        }
        if ($line -notmatch '^ ') {
            break
        }
        $indent = $line.Length - $line.TrimStart(' ').Length
        if ($indent -le $HeaderIndent) {
            break
        }
        $block.Add($line)
    }
    return $block.ToArray()
}

function Get-NotificationScriptText {
    $lines = @((Get-WorkflowText) -split "`n")
    $runIndex = Find-SingleLineIndex -Lines $lines -Pattern '^        run: \|$'
    $scriptLines = foreach ($line in @(Get-IndentedBlock -Lines $lines -HeaderIndex $runIndex -HeaderIndent 8)) {
        if ($line -eq '') {
            ''
        }
        elseif ($line -match '^          ') {
            $line.Substring(10)
        }
        else {
            throw 'ASSERTION FAILED: notification run block has indentation shallower than 10 spaces'
        }
    }
    return (@($scriptLines) -join "`n")
}

function ConvertTo-CapturedText {
    param([object[]]$Records)
    $textLines = foreach ($record in @($Records)) {
        if ($record -is [Management.Automation.ErrorRecord]) {
            $record.Exception.Message
        }
        elseif ($record -is [Management.Automation.WarningRecord]) {
            $record.Message
        }
        elseif ($record -is [Management.Automation.InformationRecord]) {
            [string]$record.MessageData
        }
        else {
            [string]$record
        }
    }
    return (@($textLines) -join "`n")
}

function Invoke-NotificationScript {
    param(
        [Parameter(Mandatory)] [hashtable]$Environment,
        [hashtable]$CurlBehavior = @{}
    )

    if ($null -eq (Get-Command curl.exe -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'ASSERTION FAILED: fake curl.exe transport is not active; refusing to run the notification script'
    }

    $settings = @{
        ExitCode     = 0
        StatusOutput = '204'
        ThrowMessage = $null
        ErrorOutput  = $null
    }
    foreach ($key in $CurlBehavior.Keys) {
        $settings[$key] = $CurlBehavior[$key]
    }
    $script:FakeCurl.Calls.Clear()
    $script:FakeCurl.ExitCode = [int]$settings.ExitCode
    $script:FakeCurl.StatusOutput = $settings.StatusOutput
    $script:FakeCurl.ThrowMessage = $settings.ThrowMessage
    $script:FakeCurl.ErrorOutput = $settings.ErrorOutput

    $envNames = @(
        'GITHUB_EVENT_NAME',
        'RELEASE_ACTION',
        'RELEASE_DRAFT',
        'RELEASE_PRERELEASE',
        'RELEASE_NAME',
        'RELEASE_URL',
        'RELEASE_BODY',
        'WEBHOOK_URL'
    )
    $savedValues = @{}
    foreach ($name in $envNames) {
        $savedValues[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }

    $records = @()
    $failure = $null
    try {
        foreach ($name in $envNames) {
            if ($Environment.ContainsKey($name) -and $null -ne $Environment[$name]) {
                [Environment]::SetEnvironmentVariable($name, [string]$Environment[$name], 'Process')
            }
            else {
                [Environment]::SetEnvironmentVariable($name, $null, 'Process')
            }
        }
        $notificationScript = [scriptblock]::Create((Get-NotificationScriptText))
        $global:LASTEXITCODE = 0
        try {
            $records = @(& $notificationScript *>&1)
        }
        catch {
            $failure = $_
        }
    }
    finally {
        foreach ($name in $envNames) {
            [Environment]::SetEnvironmentVariable($name, $savedValues[$name], 'Process')
        }
    }

    return [pscustomobject]@{
        Output  = ConvertTo-CapturedText -Records $records
        Failure = if ($null -eq $failure) { $null } else { $failure.Exception.Message }
        Calls   = @($script:FakeCurl.Calls)
    }
}

function Test-EligibleRelease {
    param([string]$EventName, [string]$Action, [bool]$Draft, [bool]$Prerelease)
    return (
        $EventName -ceq 'release' -and
        $Action -ceq 'published' -and
        -not $Draft -and
        -not $Prerelease
    )
}

function New-EligibleEnvironment {
    param(
        [string]$WebhookUrl = $script:SyntheticWebhook,
        [string]$ReleaseName = 'Custom Settings 0.1.0',
        [string]$ReleaseUrl = 'https://github.com/EltonZhang777/Blasphemous.CustomSettings/releases/tag/v0.1.0'
    )
    return @{
        GITHUB_EVENT_NAME  = 'release'
        RELEASE_ACTION     = 'published'
        RELEASE_DRAFT      = 'false'
        RELEASE_PRERELEASE = 'false'
        RELEASE_NAME       = $ReleaseName
        RELEASE_URL        = $ReleaseUrl
        RELEASE_BODY       = $script:ReleaseBodyCanary
        WEBHOOK_URL        = $WebhookUrl
    }
}

function Get-JsonPropertyNames {
    param($JsonObject)
    return @($JsonObject.PSObject.Properties | ForEach-Object { $_.Name })
}

function Assert-Payload {
    param(
        [string]$Payload,
        [string]$ExpectedName,
        [string]$ExpectedUrl,
        [string]$Context
    )
    Assert-True ($null -ne $Payload) "${Context}: fake curl must receive a readable payload file"
    $payloadText = [string]$Payload
    Assert-NotContains $payloadText $script:ReleaseBodyCanary "${Context}: payload must not contain the release body"
    Assert-NotContains $payloadText $script:SyntheticToken "${Context}: payload must not contain the webhook secret"
    $json = $payloadText | ConvertFrom-Json
    Assert-SequenceEqual @('content', 'allowed_mentions') (Get-JsonPropertyNames $json) "${Context}: payload must contain only the concise notification fields"
    Assert-Equal "$ExpectedName`n$ExpectedUrl" $json.content "${Context}: notification content must be the release name and URL"
    Assert-SequenceEqual @('parse') (Get-JsonPropertyNames $json.allowed_mentions) "${Context}: only mention parsing may be constrained"
    Assert-Equal 0 @($json.allowed_mentions.parse).Count "${Context}: mention parsing must be disabled"
}

$script:Tests = [ordered]@{}

$script:Tests['workflow triggers only on published release events'] = {
    $lines = @((Get-WorkflowText) -split "`n")
    $onIndex = Find-SingleLineIndex -Lines $lines -Pattern '^on:$'
    $onBody = @(Get-IndentedBlock -Lines $lines -HeaderIndex $onIndex -HeaderIndent 0 | Where-Object { $_ -ne '' })
    Assert-SequenceEqual @('  release:', '    types:', '      - published') $onBody 'the only workflow trigger must be release: types: [published]'
}

$script:Tests['workflow permissions are read-only at workflow and job level'] = {
    $lines = @((Get-WorkflowText) -split "`n")
    $topPermissionIndex = Find-SingleLineIndex -Lines $lines -Pattern '^permissions:$'
    $topPermissions = @(Get-IndentedBlock -Lines $lines -HeaderIndex $topPermissionIndex -HeaderIndent 0 | Where-Object { $_ -ne '' })
    Assert-SequenceEqual @('  contents: read') $topPermissions 'workflow permissions must be exactly contents: read'

    $jobPermissionIndex = Find-SingleLineIndex -Lines $lines -Pattern '^    permissions:$'
    $jobPermissions = @(Get-IndentedBlock -Lines $lines -HeaderIndex $jobPermissionIndex -HeaderIndent 4 | Where-Object { $_ -ne '' })
    Assert-SequenceEqual @('      contents: read') $jobPermissions 'job permissions must be exactly contents: read'
}

$script:Tests['workflow exposes only notification configuration and release fields'] = {
    $text = Get-WorkflowText
    $lines = @($text -split "`n")
    $envIndex = Find-SingleLineIndex -Lines $lines -Pattern '^        env:$'
    $envEntries = [ordered]@{}
    foreach ($line in @(Get-IndentedBlock -Lines $lines -HeaderIndex $envIndex -HeaderIndent 8)) {
        if ($line -eq '') {
            continue
        }
        if ($line -notmatch '^          ([A-Z][A-Z0-9_]*): (.+)$') {
            throw "ASSERTION FAILED: unexpected line in request-step environment: '$line'"
        }
        $key = $Matches[1]
        $value = $Matches[2]
        if ($envEntries.Contains($key)) {
            throw "ASSERTION FAILED: duplicate request-step environment key '$key'"
        }
        $envEntries[$key] = $value
    }

    $expectedEnvironment = [ordered]@{
        WEBHOOK_URL        = '${{ secrets.WEBHOOK_URL }}'
        RELEASE_ACTION     = '${{ github.event.action }}'
        RELEASE_DRAFT      = '${{ github.event.release.draft }}'
        RELEASE_PRERELEASE = '${{ github.event.release.prerelease }}'
        RELEASE_NAME       = '${{ github.event.release.name }}'
        RELEASE_URL        = '${{ github.event.release.html_url }}'
    }
    Assert-SequenceEqual @($expectedEnvironment.Keys) @($envEntries.Keys) 'request-step environment keys must be exact'
    foreach ($key in $expectedEnvironment.Keys) {
        Assert-Equal $expectedEnvironment[$key] $envEntries[$key] "request-step environment $key must come from the expected source"
    }

    $secretReferences = @([regex]::Matches($text, 'secrets\.([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    Assert-SequenceEqual @('WEBHOOK_URL') $secretReferences 'only the notification webhook secret may be referenced'

    $notificationScript = Get-NotificationScriptText
    Assert-True ($notificationScript.Trim().Length -gt 0) 'inline notification script must not be empty'
    Assert-NotContains $notificationScript '${{' 'untrusted context must not be interpolated directly into the script'
    Assert-NotContains $notificationScript 'secrets.' 'the notification script must not read secrets directly'

    $usesLines = @($lines | Where-Object { $_ -match '^\s*-?\s*uses:' })
    Assert-Equal 0 $usesLines.Count 'workflow must not use actions such as checkout or artifact upload'
    $forbidden = @(
        'actions/checkout',
        'upload-artifact',
        'download-artifact',
        'id-token',
        'packages:',
        'contents: write',
        'pull-requests:',
        'actions:',
        'GITHUB_TOKEN',
        'github.token',
        'dotnet',
        'nuget',
        'gh release',
        'gh api',
        'gh pr',
        'gh issue',
        '--prerelease',
        'make_latest',
        'release.yml'
    )
    foreach ($token in $forbidden) {
        Assert-NotContains $text $token "workflow must not contain forbidden capability or command '$token'"
    }
}

$script:Tests['job runs only for an eligible published stable release'] = {
    $lines = @((Get-WorkflowText) -split "`n")
    $ifIndex = Find-SingleLineIndex -Lines $lines -Pattern '^    if: .+$'
    $ifExpression = $lines[$ifIndex].Substring(8)
    $compact = $ifExpression -replace '\s+', ''
    Assert-Equal $script:ExpectedEligibility $compact 'job if must require release/published plus non-draft/non-prerelease with no version gate'

    Assert-True (Test-EligibleRelease -EventName 'release' -Action 'published' -Draft $false -Prerelease $false) 'stable 0.x/1.x published release must be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'published' -Draft $true -Prerelease $false)) 'draft release must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'published' -Draft $false -Prerelease $true)) 'prerelease must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'published' -Draft $true -Prerelease $true)) 'draft prerelease must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'prereleased' -Draft $false -Prerelease $true)) 'prereleased action must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'created' -Draft $false -Prerelease $false)) 'non-published release action must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'release' -Action 'edited' -Draft $false -Prerelease $false)) 'edited release must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'push' -Action 'published' -Draft $false -Prerelease $false)) 'push/tag event must not be eligible'
    Assert-True (-not (Test-EligibleRelease -EventName 'create' -Action 'published' -Draft $false -Prerelease $false)) 'branch/tag creation event must not be eligible'

    $jobsIndex = Find-SingleLineIndex -Lines $lines -Pattern '^jobs:$'
    $jobsBody = @(Get-IndentedBlock -Lines $lines -HeaderIndex $jobsIndex -HeaderIndent 0 | Where-Object { $_ -match '^  [A-Za-z0-9_-]+:$' })
    Assert-SequenceEqual @('  discord:') $jobsBody 'workflow must define exactly one Discord notification job'
    Find-SingleLineIndex -Lines $lines -Pattern '^    runs-on: windows-latest$' | Out-Null
    Find-SingleLineIndex -Lines $lines -Pattern '^        shell: pwsh$' | Out-Null
}

$script:Tests['missing or blank webhook warns, skips without transport, and succeeds'] = {
    foreach ($webhookValue in @($null, '', '   ', "`t`r`n")) {
        $environment = New-EligibleEnvironment
        if ($null -eq $webhookValue) {
            $environment.Remove('WEBHOOK_URL')
        }
        else {
            $environment.WEBHOOK_URL = $webhookValue
        }
        $result = Invoke-NotificationScript -Environment $environment -CurlBehavior @{ ExitCode = 7; StatusOutput = '000' }
        Assert-True ($null -eq $result.Failure) 'absent webhook configuration must not fail the job'
        Assert-Equal 0 $result.Calls.Count 'absent webhook configuration must make no HTTP request'
        Assert-Contains $result.Output '::warning' 'absent webhook configuration must emit a visible workflow warning'
        Assert-Contains $result.Output 'Discord' 'warning must name the skipped Discord integration'
        Assert-Contains $result.Output 'skip' 'warning must say the integration was skipped'
        Assert-Contains $result.Output 'no HTTP request' 'warning must state that no HTTP request was made'
        Assert-NotContains $result.Output 'Discord notification failed' 'a missing webhook is a skip, not a delivery failure'
        Assert-NotContains $result.Output 'Discord notification sent' 'a skip must not be reported as a delivered message'
        Assert-NotContains $result.Output 'delivered' 'a skip must not claim delivery'
    }
}

$script:Tests['script refuses ineligible event contexts without transport'] = {
    $cases = @(
        @{ Name = 'push event'; Set = @{ GITHUB_EVENT_NAME = 'push' } },
        @{ Name = 'create event'; Set = @{ GITHUB_EVENT_NAME = 'create' } },
        @{ Name = 'prereleased action'; Set = @{ RELEASE_ACTION = 'prereleased' } },
        @{ Name = 'created action'; Set = @{ RELEASE_ACTION = 'created' } },
        @{ Name = 'edited action'; Set = @{ RELEASE_ACTION = 'edited' } },
        @{ Name = 'missing action'; Set = @{ RELEASE_ACTION = $null } },
        @{ Name = 'draft true'; Set = @{ RELEASE_DRAFT = 'true' } },
        @{ Name = 'prerelease true'; Set = @{ RELEASE_PRERELEASE = 'true' } },
        @{ Name = 'draft and prerelease true'; Set = @{ RELEASE_DRAFT = 'true'; RELEASE_PRERELEASE = 'true' } },
        @{ Name = 'missing draft flag'; Set = @{ RELEASE_DRAFT = $null } },
        @{ Name = 'missing prerelease flag'; Set = @{ RELEASE_PRERELEASE = $null } },
        @{ Name = 'non-exact false spelling'; Set = @{ RELEASE_DRAFT = 'False' } }
    )
    foreach ($case in $cases) {
        $environment = New-EligibleEnvironment
        foreach ($key in $case.Set.Keys) {
            if ($null -eq $case.Set[$key]) {
                $environment.Remove($key)
            }
            else {
                $environment[$key] = $case.Set[$key]
            }
        }
        $result = Invoke-NotificationScript -Environment $environment
        Assert-True ($null -ne $result.Failure) "ineligible context '$($case.Name)' must be refused"
        Assert-Contains $result.Failure 'Discord notification refused' "ineligible context '$($case.Name)' must fail closed"
        Assert-Equal 0 $result.Calls.Count "ineligible context '$($case.Name)' must not invoke transport"
        Assert-NotContains $result.Output $script:SyntheticToken "ineligible context '$($case.Name)' must not echo the webhook"
        Assert-NotContains $result.Failure $script:SyntheticToken "ineligible context '$($case.Name)' failure must not echo the webhook"
        Assert-NotContains $result.Output '::warning' "ineligible context '$($case.Name)' is a refusal, not a silent skip"
    }
}

$script:Tests['eligible release sends exact concise payload through fake transport'] = {
    $environment = New-EligibleEnvironment
    $result = Invoke-NotificationScript -Environment $environment -CurlBehavior @{ ExitCode = 0; StatusOutput = '204' }

    Assert-True ($null -eq $result.Failure) 'successful fake delivery must not fail'
    Assert-Equal 1 $result.Calls.Count 'eligible release must invoke transport exactly once'
    $call = $result.Calls[0]
    $expectedArguments = @(
        '--disable',
        '--config', '-',
        '--proto', '=https',
        '--globoff',
        '--silent',
        '--fail',
        '--request', 'POST',
        '--header', 'Content-Type: application/json',
        '--data-binary', "@$($call.PayloadPath)",
        '--output', 'NUL',
        '--write-out', '%{http_code}',
        '--connect-timeout', '10',
        '--max-time', '30'
    )
    Assert-SequenceEqual $expectedArguments $call.Arguments 'curl arguments must be the fixed safe transport contract'
    Assert-Equal "url = `"$($script:SyntheticWebhook)`"" $call.Stdin 'webhook URL must reach curl only through stdin config'
    $joinedArguments = $call.Arguments -join ' '
    Assert-NotContains $joinedArguments $script:SyntheticWebhook 'webhook URL must never be a process argument'
    Assert-NotContains $joinedArguments $script:SyntheticToken 'webhook token must never be a process argument'
    Assert-NotContains $joinedArguments $script:ReleaseBodyCanary 'release body must never be a process argument'
    Assert-True (-not ($call.Arguments -contains '--location' -or $call.Arguments -contains '-L' -or $call.Arguments -contains '--insecure' -or $call.Arguments -contains '-k')) 'transport must not follow redirects or disable TLS verification'

    Assert-Payload -Payload $call.Payload -ExpectedName 'Custom Settings 0.1.0' -ExpectedUrl 'https://github.com/EltonZhang777/Blasphemous.CustomSettings/releases/tag/v0.1.0' -Context 'stable release'
    $payloadText = [string]$call.Payload
    Assert-NotContains $payloadText "`n" 'compact payload must be a single JSON line'
    Assert-True (-not (Test-Path -LiteralPath $call.PayloadPath)) 'temporary payload file must be removed after transport'

    Assert-Contains $result.Output 'Discord notification sent (HTTP 204)' 'successful response must be reported without claiming more than the HTTP result'
    Assert-NotContains $result.Output $script:SyntheticWebhook 'logs must not contain the webhook URL'
    Assert-NotContains $result.Output $script:SyntheticToken 'logs must not contain the webhook token'
    Assert-NotContains $result.Output 'Custom Settings 0.1.0' 'logs must not echo the payload'

    $result200 = Invoke-NotificationScript -Environment $environment -CurlBehavior @{ ExitCode = 0; StatusOutput = '200' }
    Assert-True ($null -eq $result200.Failure) 'any 2xx response should count as accepted'
    Assert-Equal 1 $result200.Calls.Count '2xx response must follow one transport call'
    Assert-Contains $result200.Output 'Discord notification sent (HTTP 200)' '2xx status should be reported'
}

$script:Tests['every stable version including 0.x is eligible'] = {
    $versions = @('0.0.1', '0.1.0', '0.9.9', '1.0.0', '3.4.5')
    foreach ($version in $versions) {
        $name = "Custom Settings $version"
        $url = "https://github.com/EltonZhang777/Blasphemous.CustomSettings/releases/tag/v$version"
        $environment = New-EligibleEnvironment -ReleaseName $name -ReleaseUrl $url
        $result = Invoke-NotificationScript -Environment $environment
        Assert-True ($null -eq $result.Failure) "stable version $version must be accepted"
        Assert-Equal 1 $result.Calls.Count "stable version $version must send once"
        Assert-Payload -Payload $result.Calls[0].Payload -ExpectedName $name -ExpectedUrl $url -Context "stable version $version"
    }
}

$script:Tests['hostile release text stays JSON data and unrelated body is ignored'] = {
    $hostileName = "Custom `"Settings`" \ @everyone `${{ secrets.WEBHOOK_URL }} <tag>`nSecond line"
    $url = 'https://github.com/EltonZhang777/Blasphemous.CustomSettings/releases/tag/v0.2.0'
    $environment = New-EligibleEnvironment -ReleaseName $hostileName -ReleaseUrl $url
    $result = Invoke-NotificationScript -Environment $environment

    Assert-True ($null -eq $result.Failure) 'hostile-but-valid release text must be delivered as data'
    Assert-Equal 1 $result.Calls.Count 'hostile text must still produce one notification'
    $payload = [string]$result.Calls[0].Payload
    Assert-Payload -Payload $payload -ExpectedName $hostileName -ExpectedUrl $url -Context 'hostile release text'
    Assert-NotContains $payload $script:ReleaseBodyCanary 'untrusted release body must be ignored'
    Assert-NotContains $result.Output $hostileName 'release text must not be echoed to logs'
    Assert-NotContains $result.Output $script:SyntheticToken 'logs must not expose webhook credentials'
}

$script:Tests['missing or invalid release metadata fails before transport'] = {
    $cases = @(
        @{ Name = 'missing name'; Key = 'RELEASE_NAME'; Value = $null },
        @{ Name = 'blank name'; Key = 'RELEASE_NAME'; Value = '   ' },
        @{ Name = 'missing URL'; Key = 'RELEASE_URL'; Value = $null },
        @{ Name = 'blank URL'; Key = 'RELEASE_URL'; Value = " `t" },
        @{ Name = 'non-HTTPS URL'; Key = 'RELEASE_URL'; Value = 'http://example.invalid/RELEASE_METADATA_MARKER' },
        @{ Name = 'malformed URL'; Key = 'RELEASE_URL'; Value = 'not-a-url-RELEASE_METADATA_MARKER' },
        @{ Name = 'URL with whitespace'; Key = 'RELEASE_URL'; Value = 'https://github.com/RELEASE_METADATA_MARKER with space' },
        @{ Name = 'URL with newline'; Key = 'RELEASE_URL'; Value = "https://github.com/RELEASE_METADATA_MARKER`nsecond" },
        @{ Name = 'URL with credentials'; Key = 'RELEASE_URL'; Value = 'https://user:RELEASE_METADATA_MARKER@github.com/releases' }
    )
    foreach ($case in $cases) {
        $environment = New-EligibleEnvironment
        if ($null -eq $case.Value) {
            $environment.Remove($case.Key)
        }
        else {
            $environment[$case.Key] = $case.Value
        }
        $result = Invoke-NotificationScript -Environment $environment
        Assert-True ($null -ne $result.Failure) "invalid release metadata '$($case.Name)' must fail"
        Assert-Contains $result.Failure 'Discord notification failed' "invalid release metadata '$($case.Name)' must be a visible failure"
        Assert-Equal 0 $result.Calls.Count "invalid release metadata '$($case.Name)' must not invoke transport"
        Assert-NotContains $result.Failure $script:SyntheticToken "invalid release metadata '$($case.Name)' must not echo the webhook"
        Assert-NotContains $result.Failure 'RELEASE_METADATA_MARKER' "invalid release metadata '$($case.Name)' must not echo untrusted metadata"
        Assert-NotContains $result.Output '::warning' "invalid release metadata '$($case.Name)' must not be downgraded to a skip"
    }
}

$script:Tests['invalid webhook configuration fails without transport or echo'] = {
    $invalidWebhooks = @(
        'not-a-url-SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a',
        'http://discord.com/api/webhooks/1/SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a',
        'ftp://discord.com/api/webhooks/1/SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a',
        'https://user:SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a@discord.com/api/webhooks/1/x',
        "https://discord.com/api/webhooks/1/SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a`nheader = `"X-Added: SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a`"",
        'https://discord.com/api/webhooks/1/SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a with space',
        'https:///SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a'
    )
    foreach ($invalidWebhook in $invalidWebhooks) {
        $environment = New-EligibleEnvironment -WebhookUrl $invalidWebhook
        $result = Invoke-NotificationScript -Environment $environment
        Assert-True ($null -ne $result.Failure) 'nonblank invalid webhook must fail rather than silently skip'
        Assert-Contains $result.Failure 'Discord notification failed' 'invalid webhook must be a visible failure'
        Assert-Equal 0 $result.Calls.Count 'invalid webhook must not invoke transport'
        Assert-NotContains $result.Failure $script:SyntheticToken 'invalid webhook failure must not echo the secret'
        Assert-NotContains $result.Failure 'discord.com' 'invalid webhook failure must not echo the URL'
        Assert-NotContains $result.Output $script:SyntheticToken 'invalid webhook logs must not contain the secret'
        Assert-NotContains $result.Output 'X-Added' 'invalid webhook config injection text must not be echoed'
        Assert-NotContains $result.Output '::warning' 'invalid webhook must not be downgraded to a skip'
    }
}

$script:Tests['HTTP error statuses fail visibly with sanitized diagnostics'] = {
    $sensitiveStderr = "curl: (22) stderr SYNTHETIC_WEBHOOK_TOKEN_For_Local_Fake_Only_9f3a $($script:SyntheticWebhook) Authorization: Bearer SYNTHETIC_HEADER_CANARY RESPONSE_BODY_CANARY"
    $cases = @(
        @{ ExitCode = 22; Status = '429'; MustContain = @('HTTP 429', 'curl exit code 22', 'not delivered') },
        @{ ExitCode = 22; Status = '500'; MustContain = @('HTTP 500', 'curl exit code 22', 'not delivered') },
        @{ ExitCode = 0;  Status = '400'; MustContain = @('HTTP 400', 'not delivered') },
        @{ ExitCode = 0;  Status = '404'; MustContain = @('HTTP 404', 'not delivered') },
        @{ ExitCode = 0;  Status = '503'; MustContain = @('HTTP 503', 'not delivered') },
        @{ ExitCode = 0;  Status = '302'; MustContain = @('HTTP 302', 'not delivered') }
    )
    foreach ($case in $cases) {
        $result = Invoke-NotificationScript -Environment (New-EligibleEnvironment) -CurlBehavior @{
            ExitCode     = $case.ExitCode
            StatusOutput = $case.Status
            ErrorOutput  = $sensitiveStderr
        }
        Assert-True ($null -ne $result.Failure) "HTTP $($case.Status) must fail the notification"
        Assert-Contains $result.Failure 'Discord notification failed' "HTTP $($case.Status) must be visible"
        foreach ($needle in $case.MustContain) {
            Assert-Contains $result.Failure $needle "HTTP $($case.Status) failure must include safe diagnostic '$needle'"
        }
        Assert-Equal 1 $result.Calls.Count "HTTP $($case.Status) must still have attempted the fake transport once"
        Assert-True (-not (Test-Path -LiteralPath $result.Calls[0].PayloadPath)) "HTTP $($case.Status) must remove the temporary payload file"
        foreach ($secretText in @($script:SyntheticToken, $script:SyntheticWebhook, 'Authorization:', 'SYNTHETIC_HEADER_CANARY', 'RESPONSE_BODY_CANARY', 'curl: (22)')) {
            Assert-NotContains $result.Failure $secretText "HTTP $($case.Status) failure must not expose transport stderr or secrets"
            Assert-NotContains $result.Output $secretText "HTTP $($case.Status) logs must not expose transport stderr or secrets"
        }
    }
}

$script:Tests['network and malformed transport results fail visibly with sanitized diagnostics'] = {
    $sensitiveStderr = "curl: stderr $($script:SyntheticWebhook) X-Auth: SYNTHETIC_STDERR_CANARY RESPONSE_BODY_CANARY"
    $cases = @(
        @{ Name = 'DNS exit 6'; ExitCode = 6; Status = '000'; Expect = @('HTTP transport error (curl exit code 6)', 'not delivered') },
        @{ Name = 'connect exit 7'; ExitCode = 7; Status = '000'; Expect = @('HTTP transport error (curl exit code 7)', 'not delivered') },
        @{ Name = 'timeout exit 28'; ExitCode = 28; Status = $null; Expect = @('HTTP transport error (curl exit code 28)', 'not delivered') },
        @{ Name = 'fail exit without status'; ExitCode = 22; Status = $null; Expect = @('HTTP transport error (curl exit code 22)', 'not delivered') },
        @{ Name = 'zero status with zero exit'; ExitCode = 0; Status = '000'; Expect = @('no valid HTTP status', 'not confirmed') },
        @{ Name = 'empty status'; ExitCode = 0; Status = ''; Expect = @('no valid HTTP status', 'not confirmed') },
        @{ Name = 'nonnumeric status'; ExitCode = 0; Status = 'abcSYNTHETIC_GARBLED_CANARY'; Expect = @('no valid HTTP status', 'not confirmed') },
        @{ Name = 'status plus response body'; ExitCode = 0; Status = "204`nSYNTHETIC_EXTRA_OUTPUT_CANARY"; Expect = @('no valid HTTP status', 'not confirmed') },
        @{ Name = 'multiple codes'; ExitCode = 0; Status = '204 500'; Expect = @('no valid HTTP status', 'not confirmed') },
        @{ Name = 'out of range status'; ExitCode = 0; Status = '999'; Expect = @('no valid HTTP status', 'not confirmed') }
    )
    foreach ($case in $cases) {
        $result = Invoke-NotificationScript -Environment (New-EligibleEnvironment) -CurlBehavior @{
            ExitCode     = $case.ExitCode
            StatusOutput = $case.Status
            ErrorOutput  = $sensitiveStderr
        }
        Assert-True ($null -ne $result.Failure) "transport failure '$($case.Name)' must fail the job"
        Assert-Contains $result.Failure 'Discord notification failed' "transport failure '$($case.Name)' must be visible"
        foreach ($needle in $case.Expect) {
            Assert-Contains $result.Failure $needle "transport failure '$($case.Name)' must include safe diagnostic '$needle'"
        }
        Assert-Equal 1 $result.Calls.Count "transport failure '$($case.Name)' must still have attempted the fake transport once"
        Assert-True (-not (Test-Path -LiteralPath $result.Calls[0].PayloadPath)) "transport failure '$($case.Name)' must remove the temporary payload file"
        foreach ($secretText in @($script:SyntheticToken, $script:SyntheticWebhook, 'SYNTHETIC_STDERR_CANARY', 'RESPONSE_BODY_CANARY', 'SYNTHETIC_GARBLED_CANARY', 'SYNTHETIC_EXTRA_OUTPUT_CANARY', 'Authorization:')) {
            Assert-NotContains $result.Failure $secretText "transport failure '$($case.Name)' must not expose raw transport data"
            Assert-NotContains $result.Output $secretText "transport failure '$($case.Name)' logs must not expose raw transport data"
        }
    }

    $startFailure = Invoke-NotificationScript -Environment (New-EligibleEnvironment) -CurlBehavior @{
        ThrowMessage = "simulated start failure $($script:SyntheticWebhook) X-Secret: SYNTHETIC_START_FAILURE_CANARY"
    }
    Assert-True ($null -ne $startFailure.Failure) 'a transport that cannot start must fail the notification'
    Assert-Contains $startFailure.Failure 'Discord notification failed' 'transport start failure must be visible'
    Assert-Contains $startFailure.Failure 'not delivered' 'transport start failure must state non-delivery'
    Assert-Equal 1 $startFailure.Calls.Count 'transport start failure must have attempted the fake transport once'
    Assert-True (-not (Test-Path -LiteralPath $startFailure.Calls[0].PayloadPath)) 'transport start failure must remove the temporary payload file'
    foreach ($secretText in @($script:SyntheticToken, $script:SyntheticWebhook, 'SYNTHETIC_START_FAILURE_CANARY', 'simulated start failure')) {
        Assert-NotContains $startFailure.Failure $secretText 'transport start failure must not echo inner exception details'
        Assert-NotContains $startFailure.Output $secretText 'transport start failure logs must not echo inner exception details'
    }
}

foreach ($testName in $script:Tests.Keys) {
    try {
        & $script:Tests[$testName]
        $script:PassedTests.Add($testName)
        Write-Host "PASS: $testName"
    }
    catch {
        $script:FailedTests.Add($testName)
        Write-Host "FAIL: $testName :: $($_.Exception.Message)"
    }
}

Write-Host "Release notification tests: $($script:PassedTests.Count) passed, $($script:FailedTests.Count) failed"
if ($script:FailedTests.Count -gt 0) {
    exit 1
}
exit 0
