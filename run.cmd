@echo off
rem Run the Telegram <-> OpenCode bridge in the foreground (debug/manual mode).
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
pause
exit /b %ERRORLEVEL%
