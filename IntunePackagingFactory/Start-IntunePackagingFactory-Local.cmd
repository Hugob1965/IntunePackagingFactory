@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%IntunePackagingFactory-Local.ps1"
if errorlevel 1 pause
