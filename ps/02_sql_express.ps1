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

    $setupStart = Get-Date
    $proc = Invoke-SqlExpressPackage $sqlExe $installArgs

    if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
        # Best effort: never hide the exit code below behind an error reading the log
        try {
            # Summary.txt at the log root, Summary_<machine>_<timestamp>.txt in each run's
            # folder; only ones written by this run count
            $logRoots = @(@($env:ProgramW6432, $env:ProgramFiles) | Where-Object { $_ } | Select-Object -Unique |
                ForEach-Object { Join-Path $_ 'Microsoft SQL Server\120\Setup Bootstrap\Log' })
            $summary = $logRoots | Where-Object { Test-Path -LiteralPath $_ } |
                ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter 'Summary*.txt' -Recurse -File -ErrorAction SilentlyContinue } |
                Where-Object { $_.Name -eq 'Summary.txt' -or $_.Name -match '^Summary_.+_\d{8}_\d{6}\.txt$' } |
                Where-Object { $_.LastWriteTime -ge $setupStart } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($summary) {
                $details = @(Get-Content -LiteralPath $summary.FullName |
                    Where-Object { $_ -match '^\s*(Exit message|Component name|Component error code|Error description|Feature failure reason|Reason for failure):' } |
                    ForEach-Object { $_.Trim() -replace '\s{2,}', ' ' } | Select-Object -Unique)
                Write-Err 'SQL Server setup reported:'
                foreach ($line in $details) { Write-Err "  $line" }
                Write-Err "Setup log: $($summary.FullName)"
            } else {
                Write-Err "No setup summary from this run found in $($logRoots -join ' or ')"
            }
        } catch {
            Write-Warn "Could not read the SQL Server setup log: $_"
        }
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
