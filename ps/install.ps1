#Requires -Version 5.0

. "$PSScriptRoot\_common.ps1"
Assert-Admin

$steps = @(
    '01_preflight.ps1','02_sql_express.ps1','03_vida_setup.ps1',
    '04_java_replace.ps1','05_vida_patch.ps1','06_post_install.ps1'
)

$logDir = $Script:VIDAInstallDir
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
Start-Transcript -Path "$logDir\install.log" -Append -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '============================================' -ForegroundColor White
Write-Host '  VIDA 2014D Installation' -ForegroundColor White
Write-Host '  Windows 7 Pro - Windows 11' -ForegroundColor White
Write-Host '============================================' -ForegroundColor White

$stepDescs = @{
    '01_preflight.ps1'    = 'Pre-flight checks'
    '02_sql_express.ps1'  = 'SQL Server 2014 SP3 Express'
    '03_vida_setup.ps1'   = 'VIDA 2014D setup'
    '04_java_replace.ps1' = 'Java JDK 7u80 replacement'
    '05_vida_patch.ps1'   = 'VIDA patch'
    '06_post_install.ps1' = 'Post-installation'
}

try {
    foreach ($s in $steps) {
        try {
            & "$PSScriptRoot\$s"
        } catch {
            Write-Host ''
            Write-Err "Failed during: $($stepDescs[$s])"
            Write-Err "$_"
            Write-Host ''
            Write-Info 'You can fix the issue and re-run the installer.'
            Write-Info 'Completed steps will be skipped automatically.'
            Wait-ForKey 'Press any key to exit...'
            exit 1
        }
    }

    Write-Host ''
    Write-Host '============================================' -ForegroundColor Green
    Write-Host '  VIDA 2014D installation complete!' -ForegroundColor Green
    Write-Host '============================================' -ForegroundColor Green
    Write-Host ''
    Write-Host 'A reboot is required to finish setup.' -ForegroundColor Yellow
    Write-Host ''

    $choice = Read-Host 'Reboot now? (Y/N)'
    if ($choice -eq 'Y' -or $choice -eq 'y') {
        Restart-Computer
    } else {
        Write-Info 'Remember to reboot before using VIDA.'
    }
} finally {
    Stop-Transcript -ErrorAction SilentlyContinue
}
