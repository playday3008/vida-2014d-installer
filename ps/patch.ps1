#Requires -Version 5.0

. "$PSScriptRoot\_common.ps1"
Assert-Admin

$logDir = $Script:VIDAInstallDir
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
Start-Transcript -Path "$logDir\patch.log" -Append

try {
    Write-Host ''
    Write-Host '============================================' -ForegroundColor White
    Write-Host '  VIDA 2014D Patch' -ForegroundColor White
    Write-Host '============================================' -ForegroundColor White

    & "$PSScriptRoot\_patch_apply.ps1"
} finally {
    Stop-Transcript
}

Write-Host ''
Wait-ForKey 'Press any key to exit...'
