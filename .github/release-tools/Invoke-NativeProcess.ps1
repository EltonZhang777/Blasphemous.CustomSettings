Set-StrictMode -Version Latest

function Invoke-NativeProcess {
    <#
    .SYNOPSIS
    Runs an executable without a shell and captures its output and exit code.

    .DESCRIPTION
    Arguments are passed one by one through ProcessStartInfo.ArgumentList.
    No argument is evaluated by PowerShell, cmd.exe, or a POSIX shell.
    A nonzero exit code is returned to the caller rather than converted into
    an exception. Environment variables, including an injected GH_TOKEN, are
    inherited by the child and are never included in this function's output.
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
        if ($null -eq $argument) {
            throw 'Native process arguments cannot be null.'
        }
        [void]$startInfo.ArgumentList.Add([string]$argument)
    }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "Could not start native process '$FilePath'."
        }
        # Drain both pipes concurrently so a full pipe cannot deadlock the child.
        $standardOutput = $process.StandardOutput.ReadToEndAsync()
        $standardError = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = $standardOutput.GetAwaiter().GetResult()
            StdErr = $standardError.GetAwaiter().GetResult()
        }
    } finally {
        $process.Dispose()
    }
}
