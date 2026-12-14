@echo off
rem Install or update the Telegram <-> OpenCode bridge on Windows.
rem Runs setup.ps1 with an execution-policy bypass; options are passed through.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
set "RC=%ERRORLEVEL%"
if "%~1"=="" pause
exit /b %RC%
