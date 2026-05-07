@echo off
setlocal

:: ============================================================
::  VIDA 2014D Installer
::  Requires: Windows 7 Pro - Windows 11, PowerShell 3.0+
:: ============================================================

:: --- Elevate to admin ---
net session >nul 2>&1
if %errorlevel% neq 0 (
    if "%~1"=="" (powershell -Command "Start-Process \"%~f0\" -Verb RunAs") else (powershell -Command "Start-Process \"%~f0\" -ArgumentList '%*' -Verb RunAs")
    exit /b
)

call "%~dp0_bootstrap.cmd" ps\install.ps1
set "EC=%errorlevel%"
if %EC% neq 0 pause
endlocal & exit /b %EC%
