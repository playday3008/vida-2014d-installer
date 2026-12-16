. "$PSScriptRoot\_common.ps1"

Write-Step '2/6' "SQL Server 2014 SP3 Express (instance: $($Script:SqlInstance))"

if (Test-ServiceExists $Script:SqlServiceName) {
    Write-OK "SQL Server instance $($Script:SqlInstance) already installed"
    Start-Service $Script:SqlServiceName -ErrorAction SilentlyContinue
    Start-Service 'SQLBrowser' -ErrorAction SilentlyContinue
    Wait-SqlReady | Out-Null
} else {
    $sqlExe = Get-SqlExpressPackage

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

    $proc = Invoke-SqlExpressPackage $sqlExe $installArgs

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

# Set on every run, so re-running install.cmd repairs them
$aliases = Get-SqlClientAliases
$aliasConflict = $false
foreach ($view in $Script:SqlAliasViews) {
    $where = "HKLM\$($Script:SqlAliasKeyPath)"
    if ($Script:Is64Bit) { $where += " ($($view -replace 'Registry', '')-bit view)" }
    $hklm = Open-LocalMachine $view
    try {
        $key = $hklm.CreateSubKey($Script:SqlAliasKeyPath)
        try {
            foreach ($name in $aliases.Keys) {
                $current = $key.GetValue($name)
                if ($null -eq $current) {
                    $key.SetValue($name, $aliases[$name])
                } elseif ($current -ne $aliases[$name]) {
                    $aliasConflict = $true
                    Write-Warn "SQL client alias $name in $where is already set to '$current' - leaving it"
                }
            }
        } finally { $key.Close() }
    } finally { $hklm.Close() }
}
if (-not $aliasConflict) {
    Write-OK "SQL client aliases $(@($aliases.Keys) -join ', ') -> local named pipe - OK"
}
