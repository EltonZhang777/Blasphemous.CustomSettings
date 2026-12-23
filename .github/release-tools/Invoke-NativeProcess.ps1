Set-StrictMode -Version Latest

function Invoke-NativeProcess {
    <#
    .SYNOPSIS
    Runs an executable directly, without a shell, and captures its output and
    exit code.

    .DESCRIPTION
    Arguments are passed individually through ProcessStartInfo.ArgumentList.
    Environment variables are inherited and are never copied into the result.
    A nonzero exit code is returned to the caller for explicit classification.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [string[]]$Arguments = @()
    )

    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        throw 'A native executable path is required.'
    }
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $FilePath
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $startInfo.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($argument in $Arguments) {
        if ($null -eq $argument) { throw 'Native process arguments cannot be null.' }
        [void]$startInfo.ArgumentList.Add([string]$argument)
    }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) { throw "Could not start native process '$FilePath'." }
        # Read both pipes concurrently so neither can fill and deadlock the child.
        $standardOutputTask = $process.StandardOutput.ReadToEndAsync()
        $standardErrorTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = $standardOutputTask.GetAwaiter().GetResult()
            StdErr = $standardErrorTask.GetAwaiter().GetResult()
        }
    } finally {
        $process.Dispose()
    }
}
