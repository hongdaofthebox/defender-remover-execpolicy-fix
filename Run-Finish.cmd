@echo off
setlocal EnableExtensions
title Finish Defender Removal

rem -------------------------------------------------------------------------
rem  What this does (作用):
rem    Double-click entry point for Finish-DefenderRemoval.ps1.
rem    Completes a partial "Defender Remover" run: disables the Defender
rem    services, then after a reboot deletes the service keys, the leftover
rem    folders and re-applies the policies.
rem
rem    It runs with -ExecutionPolicy Bypass so it can never be blocked by a
rem    Restricted policy, and the script elevates itself.
rem -------------------------------------------------------------------------

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell.exe"

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Finish-DefenderRemoval.ps1" %*

set "RC=%ERRORLEVEL%"
echo.
echo [exit code %RC%]
echo Press any key to close this window...
pause >nul
exit /b %RC%
