. "$PSScriptRoot\_common.ps1"

Write-Step '2/6' "SQL Server 2014 SP3 Express (instance: $($Script:SqlInstance))"

if (Test-ServiceExists $Script:SqlServiceName) {
    Write-OK "SQL Server instance $($Script:SqlInstance) already installed"
    Start-Service $Script:SqlServiceName -ErrorAction SilentlyContinue
    Start-Service 'SQLBrowser' -ErrorAction SilentlyContinue
    Wait-SqlReady | Out-Null
} else {
    $sqlExe = Invoke-Download `
        -FileName 'SQLEXPR2014SP3_x64_ENU.exe' `
        -FileName86 'SQLEXPR2014SP3_x86_ENU.exe' `
        -Url 'https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x64_ENU.exe' `
        -Url86 'https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x86_ENU.exe' `
        -WaybackUrl 'https://web.archive.org/web/2025/https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x64_ENU.exe' `
        -WaybackUrl86 'https://web.archive.org/web/2025/https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x86_ENU.exe'

    if (-not $sqlExe) {
        throw 'SQL Server Express download failed. See errors above.'
    }

    Write-Info 'Installing SQL Server 2014 SP3 Express...'
    Write-Info 'This may take several minutes...'

    $instName = $Script:SqlInstance.ToUpper()
    $installArgs = '/ACTION=Install /IACCEPTSQLSERVERLICENSETERMS ' +
        "/INSTANCENAME=$instName /SAPWD=$($Script:SqlPassword) /SECURITYMODE=SQL " +
        "/SQLCOLLATION=$($Script:SqlCollation) " +
        '/SQLSVCACCOUNT="NT AUTHORITY\SYSTEM" /BROWSERSVCSTARTUPTYPE=Automatic ' +
        '/TCPENABLED=1 /HIDECONSOLE /ENU /QS'

    $proc = Start-Process -FilePath $sqlExe -ArgumentList $installArgs -Wait -PassThru

    if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
        throw "SQL Server installation failed with exit code $($proc.ExitCode)."
    }
    if ($proc.ExitCode -eq 3010) {
        Write-Info 'Reboot will be required after installation completes (exit code 3010)'
    }

    if (-not (Test-ServiceExists $Script:SqlServiceName)) {
        throw "Service $($Script:SqlServiceName) not found after installation."
    }

    Start-Service $Script:SqlServiceName -ErrorAction SilentlyContinue
    Start-Service 'SQLBrowser' -ErrorAction SilentlyContinue
    Wait-SqlReady | Out-Null

    Write-OK "SQL Server 2014 SP3 Express installed (instance: $($Script:SqlInstance))"
}
