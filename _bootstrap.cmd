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
echo %PS_VER%| findstr /r /x "[0-9][0-9]*" >nul
if errorlevel 1 (
    echo ERROR: Could not determine the PowerShell version.
    exit /b 1
)
if %PS_VER% lss 5 (
    echo ERROR: PowerShell 5.0 or higher required. Found: %PS_VER%
    echo.
    echo Windows 8: upgrade to Windows 8.1 first, WMF 5.1 does not support Windows 8
    echo Windows 7 SP1 / 8.1: Install Windows Management Framework 5.1
    echo   https://www.microsoft.com/en-us/download/details.aspx?id=54616
    echo   Windows 7 needs .NET Framework 4.5.2 or later before WMF 5.1 installs
    exit /b 1
)

powershell -ExecutionPolicy Bypass -NoProfile -File "%~dp0%~1"
exit /b %errorlevel%
