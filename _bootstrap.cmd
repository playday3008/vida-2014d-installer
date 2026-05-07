@echo off
:: Shared bootstrap: PowerShell version check + script launch
:: Usage: call _bootstrap.cmd <ps1-path>

if "%~1"=="" (
    echo ERROR: No script specified.
    exit /b 1
)

set "PS_VER="
for /f %%v in ('powershell -NoProfile -Command "$PSVersionTable.PSVersion.Major" 2^>nul') do set "PS_VER=%%v"
if not defined PS_VER (
    echo ERROR: PowerShell not found.
    exit /b 1
)
if "%PS_VER%" lss "3" (
    echo ERROR: PowerShell 3.0 or higher required. Found: %PS_VER%
    echo.
    echo Windows 7: Install Windows Management Framework 5.1
    echo   https://www.microsoft.com/en-us/download/details.aspx?id=54616
    exit /b 1
)

powershell -ExecutionPolicy Bypass -NoProfile -File "%~dp0%~1"
exit /b %errorlevel%
