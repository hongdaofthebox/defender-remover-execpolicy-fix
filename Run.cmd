@echo off
setlocal EnableExtensions
title Defender Remover - Execution Policy Fix

rem -------------------------------------------------------------------------
rem  What this does (作用):
rem    Double-click entry point for Run-DefenderRemover.ps1.
rem    It launches PowerShell with -ExecutionPolicy Bypass so that this fix can
rem    never suffer the very failure it is meant to repair: a Restricted
rem    execution policy blocking a .ps1 file from loading.
rem -------------------------------------------------------------------------

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell.exe"

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-DefenderRemover.ps1" %*

set "RC=%ERRORLEVEL%"
if not "%~1"=="" exit /b %RC%

echo.
if not "%RC%"=="0" (
    echo [exit code %RC%] Something went wrong. The log is in:
    echo   %LOCALAPPDATA%\DefenderRemoverFix\logs\
)
echo Press any key to close this window...
pause >nul
exit /b %RC%
