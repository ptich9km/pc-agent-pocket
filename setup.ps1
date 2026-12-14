#Requires -Version 5.1
<#
.SYNOPSIS
    Installer for the Telegram <-> OpenCode bridge (Windows).

.DESCRIPTION
    1. Checks Python >= 3.8 and the opencode binary.
    2. Installs bridge.py into %APPDATA%\tg-opencode\.
    3. Creates the bot token file if missing (never overwrites an existing one).
    4. Stores the opencode binary path in config.json (autodetected if omitted).
    5. Registers a Scheduled Task that starts the bridge at logon.
    6. Prints the pairing code to send to the bot.

.PARAMETER Yes
    Accept default answers (non-interactive).
.PARAMETER Check
    Verify prerequisites only, change nothing.
.PARAMETER SkipTokenCheck
    Do not validate the token against Telegram.
.PARAMETER OpenCodeBin
    Explicit path to opencode.exe instead of autodetection.
.PARAMETER Uninstall
    Stop and remove the scheduled task and the installed script.
.PARAMETER Purge
    With -Uninstall, also delete token, state, config and log.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Check

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -OpenCodeBin C:\Tools\opencode\opencode.exe
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$Check,
    [switch]$SkipTokenCheck,
    [switch]$Uninstall,
    [switch]$Purge,
    [string]$OpenCodeBin = ""
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ScriptDir = $PSScriptRoot
$TaskName = "tg-opencode"
$AppData = $env:APPDATA
if (-not $AppData) {
    $AppData = Join-Path $env:USERPROFILE "AppData\Roaming"
}
$ConfigDir = Join-Path $AppData "tg-opencode"
$TokenDir = Join-Path $ConfigDir "token"
$TokenFile = Join-Path $TokenDir "token"
$StateFile = Join-Path $ConfigDir "state.json"
$ConfigFile = Join-Path $ConfigDir "config.json"
$LogFile = Join-Path $ConfigDir "bridge.log"

function Say([string]$Message) {
    Write-Host $Message
}

function Warn([string]$Message) {
    Write-Warning $Message
}

function Die([string]$Message) {
    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

function Ask([string]$Question) {
    if ($Yes) {
        return $true
    }
    $answer = Read-Host "$Question [Y/n]"
    if ([string]::IsNullOrWhiteSpace($answer)) {
        return $true
    }
    return $answer -match '^[Yy]'
}

function Read-Secret([string]$Prompt) {
    $secure = Read-Host -AsSecureString $Prompt
    if ($null -eq $secure) {
        return ""
    }
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

function Write-Utf8File([string]$Path, [string]$Text) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Find-Python {
    $seen = @{}
    foreach ($name in @("py.exe", "python.exe")) {
        $commands = @(Get-Command $name -CommandType Application -ErrorAction SilentlyContinue)
        foreach ($command in $commands) {
            $exe = $command.Source
            if (-not $exe -or $seen.ContainsKey($exe)) {
                continue
            }
            $seen[$exe] = $true
            $launcher = @()
            if ([IO.Path]::GetFileName($exe) -ieq "py.exe") {
                $launcher = @("-3")
            }
            & $exe @launcher -c "import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)" 2>$null
            if ($LASTEXITCODE -ne 0) {
                continue
            }
            $python = (& $exe @launcher -c "import sys; print(sys.executable)" 2>$null | Select-Object -First 1)
            if (-not $python) {
                continue
            }
            $python = $python.Trim()
            if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
                continue
            }
            $pythonw = Join-Path (Split-Path -Parent $python) "pythonw.exe"
            if (-not (Test-Path -LiteralPath $pythonw -PathType Leaf)) {
                $pythonw = $python
            }
            return [pscustomobject]@{ Python = $python; Pythonw = $pythonw }
        }
    }
    return $null
}

function Find-OpenCode {
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($OpenCodeBin) {
        $candidates.Add($OpenCodeBin)
    }
    if ($env:OPENCODE_BIN) {
        $candidates.Add($env:OPENCODE_BIN)
    }
    foreach ($command in @(Get-Command opencode -CommandType Application -ErrorAction SilentlyContinue)) {
        if ($command.Source) {
            $candidates.Add($command.Source)
        }
    }
    if ($env:USERPROFILE) {
        $candidates.Add((Join-Path $env:USERPROFILE ".opencode\bin\opencode.exe"))
    }
    if ($env:LOCALAPPDATA) {
        $candidates.Add((Join-Path $env:LOCALAPPDATA "opencode\bin\opencode.exe"))
    }
    if ($env:APPDATA) {
        $candidates.Add((Join-Path $env:APPDATA "opencode\bin\opencode.exe"))
    }
    if ($env:ProgramFiles) {
        $candidates.Add((Join-Path $env:ProgramFiles "opencode\opencode.exe"))
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }
    }
    return $null
}

function Write-BridgeConfig([string]$Binary) {
    $data = @{}
    if (Test-Path -LiteralPath $ConfigFile) {
        try {
            $existing = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($property in $existing.PSObject.Properties) {
                $data[$property.Name] = $property.Value
            }
        }
        catch {
            # A broken config must not block installation; it is replaced.
        }
    }
    $data["opencode_bin"] = $Binary
    $json = $data | ConvertTo-Json -Depth 5
    Write-Utf8File -Path $ConfigFile -Text ($json + "`n")
}

function Protect-Config {
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls $ConfigDir /inheritance:r /grant:r "${me}:(OI)(CI)F" /T | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Warn "could not restrict access to $ConfigDir (icacls failed)"
    }
}

function Test-Token([string]$Token) {
    try {
        $response = Invoke-RestMethod -Uri "https://api.telegram.org/bot$Token/getMe" -TimeoutSec 15
    }
    catch {
        $httpResponse = $_.Exception.Response
        if ($httpResponse) {
            $status = [int]$httpResponse.StatusCode
            if ($status -ge 400 -and $status -lt 500) {
                [Console]::Error.WriteLine("ERROR: Telegram rejected the token (HTTP $status)")
                return $false
            }
        }
        Warn "could not reach Telegram API ($($_.Exception.Message)); skipping validation"
        return $true
    }
    if ($response.ok) {
        Say ("ok: token valid, bot @{0}" -f $response.result.username)
        return $true
    }
    [Console]::Error.WriteLine("ERROR: Telegram rejected the token: $($response.description)")
    return $false
}

function Get-BridgeTask {
    return Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}

function Stop-BridgeTask {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}

function Register-BridgeTask([string]$Pythonw) {
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $bridge = Join-Path $ConfigDir "bridge.py"
    $action = New-ScheduledTaskAction -Execute $Pythonw -Argument ('"{0}"' -f $bridge) -WorkingDirectory $env:USERPROFILE
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Description "Telegram bridge for OpenCode" -Force | Out-Null
}

function Show-Status {
    $task = Get-BridgeTask
    if (-not $task) {
        Warn "task $TaskName is not installed from this script"
        return
    }
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Say ("task: {0} ({1})" -f $task.TaskName, $task.State)
    Say ("last run: {0}, result: {1}" -f $info.LastRunTime, $info.LastTaskResult)
    Say ""
    Say "Last log lines:"
    if (Test-Path -LiteralPath $LogFile) {
        Get-Content -LiteralPath $LogFile -Tail 20 -Encoding UTF8
    }
    else {
        Say "(no log yet)"
    }
}

function Restart-Bridge {
    if (-not (Get-BridgeTask)) {
        Warn "task $TaskName is not installed; run the installer first"
        return
    }
    Stop-BridgeTask
    Start-ScheduledTask -TaskName $TaskName
    Say "ok: task restarted"
}

function Get-LogLines([int]$Count) {
    if (-not (Test-Path -LiteralPath $LogFile)) {
        return @()
    }
    return @(Get-Content -LiteralPath $LogFile -Tail $Count -Encoding UTF8 -ErrorAction SilentlyContinue)
}

function Get-PairingCode {
    $lines = Get-LogLines 500
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -match 'pairing required, code: ([0-9]+)') {
            return $Matches[1]
        }
    }
    return $null
}

function Get-BotName {
    $lines = Get-LogLines 500
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -match 'bridge started as (@[A-Za-z0-9_]+)') {
            return $Matches[1]
        }
    }
    return $null
}

function Get-StartCount {
    if (-not (Test-Path -LiteralPath $LogFile)) {
        return 0
    }
    return @(Get-LogLines 100000 | Where-Object { $_ -match 'bridge started as' }).Count
}

function Invoke-Check {
    Say "== Checking prerequisites =="
    $python = Find-Python
    if (-not $python) {
        Die "Python 3.8+ not found (install it from https://www.python.org/)"
    }
    Say ("ok: python at {0}" -f $python.Python)
    $binary = Find-OpenCode
    if ($OpenCodeBin -and -not $binary) {
        Die "opencode binary not found: $OpenCodeBin"
    }
    if ($binary) {
        Say ("ok: opencode binary at {0}" -f $binary)
    }
    else {
        Warn "opencode binary not found; pass -OpenCodeBin <path>"
    }
    Say "== Check-only mode: nothing was changed =="
}

function Invoke-Uninstall {
    Say "== Uninstalling =="
    if (Get-BridgeTask) {
        Stop-BridgeTask
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Say "ok: scheduled task removed"
    }
    foreach ($file in @((Join-Path $ConfigDir "bridge.py"), (Join-Path $ConfigDir "bridge.py.bak"))) {
        if (Test-Path -LiteralPath $file) {
            Remove-Item -LiteralPath $file -Force
        }
    }
    Say "ok: installed script removed"
    if ($Purge) {
        if (Ask "Also delete token, state, config and log ($ConfigDir)?") {
            Remove-Item -LiteralPath $ConfigDir -Recurse -Force
            Say "ok: config directory removed"
        }
    }
    else {
        Say "kept: token/state/config/log in $ConfigDir (use -Purge to remove them)"
    }
}

# ---- uninstall / check modes -------------------------------------------------

if ($Uninstall) {
    Invoke-Uninstall
    exit 0
}

if ($Check) {
    Invoke-Check
    exit 0
}

# ---- prerequisites -----------------------------------------------------------

Say "== Checking prerequisites =="
if (-not (Test-Path -LiteralPath (Join-Path $ScriptDir "bridge.py") -PathType Leaf)) {
    Die "bridge.py not found next to setup.ps1 ($ScriptDir)"
}
Say "ok: bridge.py found"

$Python = Find-Python
if (-not $Python) {
    Die "Python 3.8+ not found (install it from https://www.python.org/)"
}
Say ("ok: python at {0}" -f $Python.Python)

$Detected = Find-OpenCode
if ($OpenCodeBin -and -not $Detected) {
    Die "opencode binary not found: $OpenCodeBin"
}
if (-not $Detected -and -not $Yes -and [Environment]::UserInteractive) {
    $answer = Read-Host "opencode binary not found automatically. Path to opencode.exe (empty to skip)"
    if (-not [string]::IsNullOrWhiteSpace($answer)) {
        if (-not (Test-Path -LiteralPath $answer -PathType Leaf)) {
            Die "opencode binary not found: $answer"
        }
        $Detected = (Resolve-Path -LiteralPath $answer).ProviderPath
    }
}
if ($Detected) {
    Say ("ok: opencode binary at {0}" -f $Detected)
}
else {
    Warn "opencode binary not found; configure it later with -OpenCodeBin or config.json"
}

# ---- install the script ------------------------------------------------------

Say "== Installing bridge.py =="
New-Item -ItemType Directory -Force -Path $ConfigDir, $TokenDir | Out-Null

$Source = Join-Path $ScriptDir "bridge.py"
$Target = Join-Path $ConfigDir "bridge.py"
if ((Test-Path -LiteralPath $Target) -and ((Get-FileHash -LiteralPath $Source).Hash -ne (Get-FileHash -LiteralPath $Target).Hash)) {
    Copy-Item -LiteralPath $Target -Destination "$Target.bak" -Force
    Say "previous copy saved as $Target.bak"
}
Copy-Item -LiteralPath $Source -Destination $Target -Force
Say "ok: installed $Target"

# ---- opencode binary path ----------------------------------------------------

Say "== OpenCode binary path =="
if ($Detected) {
    Write-BridgeConfig $Detected
    Say "ok: saved opencode_bin to $ConfigFile"
}
else {
    Say "no path configured; the bridge will autodetect opencode at runtime"
}

# ---- bot token ---------------------------------------------------------------

Say "== Bot token =="
if ((Test-Path -LiteralPath $TokenFile) -and ((Get-Item -LiteralPath $TokenFile).Length -gt 0)) {
    Say "ok: existing token kept ($TokenFile)"
}
else {
    if (-not [Environment]::UserInteractive) {
        Die "no token found and the session is not interactive; create $TokenFile manually"
    }
    $token = Read-Secret "Paste the Telegram bot token (from @BotFather)"
    if ([string]::IsNullOrWhiteSpace($token)) {
        Die "empty token"
    }
    if (-not $SkipTokenCheck) {
        if (-not (Test-Token $token)) {
            Die "token validation failed (use -SkipTokenCheck to bypass)"
        }
    }
    Write-Utf8File -Path $TokenFile -Text ($token.Trim() + "`n")
    Say "ok: token saved to $TokenFile"
}

Protect-Config

# ---- scheduled task ----------------------------------------------------------

Say "== Scheduled task =="
$previousStarts = Get-StartCount
if (Get-BridgeTask) {
    Stop-BridgeTask
    Start-Sleep -Milliseconds 500
}
try {
    Register-BridgeTask $Python.Pythonw
}
catch {
    Die "could not register the scheduled task: $($_.Exception.Message)"
}
Start-ScheduledTask -TaskName $TaskName
Say "ok: task $TaskName registered and started"

# ---- pairing -----------------------------------------------------------------

$deadline = (Get-Date).AddSeconds(15)
while ((Get-Date) -lt $deadline) {
    if ((Get-StartCount) -gt $previousStarts) {
        break
    }
    Start-Sleep -Milliseconds 500
}

$bot = Get-BotName
$code = Get-PairingCode
Say ""
Say "== Done =="
if (Test-Path -LiteralPath $StateFile) {
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($state.chat_id) {
            Say "ok: the bot is already bound to a chat; nothing to pair."
            Say "The bridge serves only that chat, every other chat is ignored."
            exit 0
        }
    }
    catch {
        # Fall through to the pairing instructions.
    }
}
if ($code) {
    Say "Next step - pair the bridge with your Telegram chat:"
    Say ""
    if ($bot) {
        Say "  1. Open the bot $bot in Telegram"
    }
    else {
        Say "  1. Open your bot in Telegram (its @name is in the log below)"
    }
    Say "  2. Send it exactly this message:  /pair $code"
    Say ""
    Say "The code is a one-time password the bridge prints on start; it stays"
    Say "valid across restarts and changes only when state.json is deleted"
    Say "(-Uninstall -Purge). All chats except the paired one are ignored."
}
else {
    Say "The bridge has not written a pairing code yet (it may still be starting)."
    Say "Read it in a few seconds from:"
    Say "  $LogFile"
    Say "Then send '/pair <code>' to the bot from the Telegram chat you want to bind."
}
