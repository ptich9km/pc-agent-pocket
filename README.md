# pc-agent-pocket — Telegram bridge for OpenCode

A single-file Python bridge that turns Telegram into a pocket remote control
for an AI coding agent on your PC. It forwards Telegram messages into a pinned
OpenCode session and relays answers, permission requests and progress back.
No third-party Python dependencies (stdlib only).

Because it talks to OpenCode, the agent can run on any model provider OpenCode
supports — Kimi (Moonshot), Claude, GPT, GLM, Gemini and others. Switch with
`/model` in Telegram.

## Contents

| File              | Purpose                                            |
|-------------------|----------------------------------------------------|
| `bridge.py`       | The bridge program (the only script it consists of)|
| `setup.sh`        | Linux installer: checks, install, token, service, uninstall |
| `run.sh`          | Linux foreground launcher for manual/debug runs    |
| `setup.ps1`       | Windows installer: checks, install, token, scheduled task, uninstall |
| `run.ps1`         | Windows foreground launcher for manual/debug runs  |
| `install.cmd`     | Windows convenience wrapper for `setup.ps1`        |
| `run.cmd`         | Windows convenience wrapper for `run.ps1`          |
| `make_installer.sh` | Builds distributable packages into `dist/`       |
| `dist/…-linux.tar.gz` | Archive package: unpack, run `setup.sh`        |
| `dist/…-linux.run`    | Single-file self-extracting Linux installer    |
| `dist/…-windows.zip`  | Archive package: unpack, run `install.cmd`     |

Runtime data is **not** part of this folder and is never copied here:
the bot token, session state, config and log live in
`~/.config/tg-opencode/` on Linux (`token/token`, `state.json`, `config.json`,
`bridge.log`) and in `%APPDATA%\tg-opencode\` on Windows. The token is a
secret — keep it out of shared folders and repositories.

## Requirements

- Python **3.8+** (walrus operator is used) on Linux or Windows
- OpenCode installed (the installer autodetects it; see below)
- A Telegram bot token from [@BotFather](https://t.me/BotFather)
- Linux: systemd (user session) for the service mode — optional, `run.sh`
  works without it
- Windows 10/11: PowerShell 5.1+ (built in) for the scheduled-task mode —
  optional, `run.ps1` works without it

## Install

### Linux

From this folder:

```bash
cd pc-agent-pocket
./setup.sh            # interactive menu (install / check / status / uninstall)
./setup.sh --check    # only verify prerequisites, change nothing
./setup.sh -y         # non-interactive
./setup.sh --opencode-bin /path/to/opencode   # explicit binary path
```

From a distribution package (copy one file to the target Linux machine):

```bash
./pc-agent-pocket-1.0.0-linux.run            # self-extracting installer
./pc-agent-pocket-1.0.0-linux.run --check    # verify only
./pc-agent-pocket-1.0.0-linux.run --extract-only [dir]   # just unpack
# or the archive variant:
tar xzf pc-agent-pocket-1.0.0-linux.tar.gz
cd pc-agent-pocket && ./setup.sh
```

### Windows

Unpack `pc-agent-pocket-1.0.0-windows.zip`, then double-click
`install.cmd` (or run it from a terminal):

```bat
install.cmd
install.cmd -Check
install.cmd -Yes -SkipTokenCheck
install.cmd -OpenCodeBin C:\Tools\opencode\opencode.exe
```

The Windows installer registers a Scheduled Task (`tg-opencode`) that starts
the bridge at logon with `pythonw.exe`, so no console window stays open.
Manage it with:

```powershell
Get-ScheduledTask -TaskName tg-opencode
Start-ScheduledTask -TaskName tg-opencode
Stop-ScheduledTask -TaskName tg-opencode
```

### opencode binary path

The installers autodetect the binary in this order: `config.json`
(`opencode_bin`), the `OPENCODE_BIN` environment variable, `PATH`, then common
install locations for the platform. Pass `--opencode-bin PATH` (Linux) or
`-OpenCodeBin PATH` (Windows) to override detection; the chosen path is saved
to `config.json` and read by the bridge at runtime. If the saved path
disappears, the bridge falls back to autodetection and logs which path it uses.

### Rebuild packages

```bash
./make_installer.sh     # produces dist/*-linux.tar.gz, dist/*-linux.run, dist/*-windows.zip
```

## Uninstall

```bash
./setup.sh --uninstall          # stop service, remove unit and installed script
./setup.sh --uninstall --purge  # also delete token, state, config and log (asks first)
```

On Windows:

```bat
install.cmd -Uninstall
install.cmd -Uninstall -Purge
```

The installer:

1. verifies Python 3.8+ and the `opencode` binary;
2. installs `bridge.py` into the per-user data directory
   (`~/.config/tg-opencode/` or `%APPDATA%\tg-opencode\`; previous copy is
   backed up as `bridge.py.bak` if it differs);
3. saves the resolved binary path to `config.json`;
4. keeps an existing token, or asks for one and validates it via Telegram
   `getMe` (`--skip-token-check` / `-SkipTokenCheck` to bypass);
5. Linux: writes `~/.config/systemd/user/tg-opencode.service` and
   enables/starts it; Windows: registers the `tg-opencode` Scheduled Task at
   logon (asks before restarting an already running instance);
6. prints the pairing code and the bot @name to send `/pair <code>` (see below).

## First start / pairing

The bot is an interactive shell for this machine, so it serves exactly one
chat, bound once. While no chat is bound, the bridge writes a one-time
six-digit code to its log on start:

```
pairing required, code: 470699
```

`NNNNNN` is only a placeholder for that number. After installation `setup.sh`
prints the real code ready to copy; to read it again:

```bash
journalctl --user -u tg-opencode.service -n 100 | grep 'pairing required'
grep 'pairing required' ~/.config/tg-opencode/bridge.log   # last line wins
```

On Windows the log is at `%APPDATA%\tg-opencode\bridge.log`:

```powershell
Select-String -Path "$env:APPDATA\tg-opencode\bridge.log" -Pattern 'pairing required' | Select-Object -Last 1
```

Then open the bot in Telegram (its @name is printed by the installer and in
the `bridge started as @...` log line) and send `/pair <code>` from the chat
you want to bind. All other chats are ignored. The code survives restarts; it
is regenerated only when `state.json` is deleted (`--uninstall --purge` /
`-Uninstall -Purge`).

## Operate

Linux:

```bash
systemctl --user status tg-opencode.service
systemctl --user restart tg-opencode.service
journalctl --user -u tg-opencode.service -f      # live log
./run.sh                                          # foreground (stop the service first)
```

Windows:

```powershell
Get-ScheduledTask -TaskName tg-opencode
Stop-ScheduledTask  -TaskName tg-opencode
Start-ScheduledTask -TaskName tg-opencode
Get-Content "$env:APPDATA\tg-opencode\bridge.log" -Tail 30 -Wait   # live log
.\run.cmd                                          # foreground (stop the task first)
```

Telegram commands: `/status`, `/context`, `/sessions`, `/model`, `/agent`,
`/history`, `/form`, `/compact`, `/folder`, `/browse`, `/menu`, `/help`.
Tool permissions are never auto-approved — they arrive as inline buttons and
must be pressed in Telegram.

## Notes

- The default workdir is your home directory (`WORKDIR` in `bridge.py`,
  `os.path.expanduser("~")`); change it in Telegram with `/folder` at runtime
  (persisted in `state.json`).
- Internal runtime names are deliberately kept as `tg-opencode`: the service
  `tg-opencode.service`, the task `tg-opencode` and the data directory.
  Renaming them would orphan an existing installation.
- Only one instance may poll the bot at a time; `run.sh` refuses to start
  while the service is active, and `run.ps1` refuses while the task runs.
- The Linux service wraps the bridge in `systemd-inhibit` so the machine does
  not sleep while the bridge runs. The Windows task starts at logon instead.
- `/shutdown` and `/suspend` are implemented for both platforms. On Windows,
  suspend uses `rundll32 powrprof.dll,SetSuspendState`; with hibernation
  enabled Windows may hibernate instead of sleep.
- Windows support is new and has not been tested on a physical Windows machine
  in this repository; report issues with the log file attached.

## License

MIT — see [LICENSE](LICENSE).
