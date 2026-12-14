#Requires -Version 5.1
<#
.SYNOPSIS
    Run the Telegram <-> OpenCode bridge in the foreground (debug/manual mode).

.NOTES
    Only one bridge instance may poll the bot at a time. If the scheduled task
    tg-opencode is running, stop it first:
        Stop-ScheduledTask -TaskName tg-opencode
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ScriptDir = $PSScriptRoot
$TaskName = "tg-opencode"

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task -and $task.State -eq "Running") {
    [Console]::Error.WriteLine("ERROR: task $TaskName is running; stop it first to avoid double polling:")
    [Console]::Error.WriteLine("       Stop-ScheduledTask -TaskName $TaskName")
    exit 1
}

$python = $null
foreach ($name in @("py.exe", "python.exe")) {
    $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) {
        continue
    }
    $launcher = @()
    if ([IO.Path]::GetFileName($command.Source) -ieq "py.exe") {
        $launcher = @("-3")
    }
    & $command.Source @launcher -c "import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)" 2>$null
    if ($LASTEXITCODE -eq 0) {
        $python = $command.Source
        $pythonLauncher = $launcher
        break
    }
}
if (-not $python) {
    [Console]::Error.WriteLine("ERROR: Python 3.8+ not found")
    exit 1
}

& $python @pythonLauncher (Join-Path $ScriptDir "bridge.py")
exit $LASTEXITCODE
