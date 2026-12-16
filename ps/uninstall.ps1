#Requires -Version 5.0

. "$PSScriptRoot\_common.ps1"
Assert-Admin

Write-Host ''
Write-Host '============================================' -ForegroundColor White
Write-Host '  VIDA 2014D Cleanup / Uninstall' -ForegroundColor White
Write-Host '============================================' -ForegroundColor White
Write-Host ''
Write-Host 'This will remove VIDA and all related components:' -ForegroundColor Yellow
Write-Host '  - VIDA application and data' -ForegroundColor Yellow
Write-Host '  - SQL Server VIDA instance' -ForegroundColor Yellow
Write-Host '  - DiCE drivers' -ForegroundColor Yellow
Write-Host '  - Related registry entries' -ForegroundColor Yellow
Write-Host ''

$confirm = Read-Host 'Type YES to continue'
if ($confirm -ne 'YES') {
    Write-Info 'Cancelled.'
    exit 0
}

# ---- Step 1: Stop processes and services ----
Write-Step '1/6' 'Stopping VIDA processes and services'
Stop-VidaProcesses

$instUpper = $Script:SqlInstance.ToUpper()
# Shared services are started again after step 2 if other SQL instances keep them
$sharedSqlServices = @('SQLBrowser', 'MSSQLServerADHelper100', 'SQLWriter')
$sharedSqlRunning = @($sharedSqlServices | Where-Object {
    $s = Get-Service -Name $_ -ErrorAction SilentlyContinue
    $s -and $s.Status -eq 'Running'
})
foreach ($svc in @("MSSQL`$$instUpper", 'SQLBrowser', "SQLAgent`$$instUpper",
                    'MSSQLServerADHelper100', 'SQLWriter')) {
    $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
    if ($s) {
        Stop-Service $svc -Force -ErrorAction SilentlyContinue
        Write-Info "Stopped: $svc"
    }
}

# ---- Step 2: Uninstall applications ----
Write-Step '2/6' 'Uninstalling applications'

$uninstallPaths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$patterns = @(
    '^VIDA$'
    'DiCE'
    'Dice'
    'IsoView'
    'ITEDO'
    'Java SE Development Kit 7'
)
# Shared SQL Server 2014 components, removed only together with the last instance. The
# SQL Server 2012 Native Client and ODBC Driver 11 for SQL Server that SQL Express also
# installs are kept: they are client libraries other software may use.
$sqlSharedPatterns = @(
    'SQL Server.*2014.*Setup'
    'SQL Server Browser'
    'VSS Writer for SQL Server 2014'
    'Microsoft SQL Server 2014'
)
$rsFxProductCode = '{8FB7A1C3-87C4-4933-BE1D-6372CAF6A72E}'

# An x86 SQL Server on x64 Windows registers under Wow6432Node
$sqlRegRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server'
)

# Instance name -> @{ Id = instance ID; Root = registry root it was found under }, for the
# database engine (SQL), Analysis Services (OLAP) or Reporting Services (RS)
function Get-SqlInstanceMap([string]$Kind = 'SQL') {
    $result = @{}
    foreach ($root in $sqlRegRoots) {
        $key = Get-Item "$root\Instance Names\$Kind" -ErrorAction SilentlyContinue
        if (-not $key) { continue }
        foreach ($n in $key.GetValueNames()) {
            if ($n -and -not $result.ContainsKey($n)) { $result[$n] = @{ Id = $key.GetValue($n); Root = $root } }
        }
    }
    return $result
}

function Invoke-Uninstall([string]$Name, [string]$FilePath, [string]$Arguments) {
    Write-Info "Uninstalling: $Name"
    $spArgs = @{ FilePath = $FilePath; Wait = $true; PassThru = $true }
    if ($Arguments) { $spArgs.ArgumentList = $Arguments }
    try {
        $proc = Start-Process @spArgs
    } catch {
        Write-Warn "  Could not uninstall $($Name): $_"
        return
    }
    # 1605: not installed (anymore), 3010: done, reboot required
    if (@(0, 1605, 3010) -notcontains $proc.ExitCode) {
        Write-Warn "  Uninstall of $Name failed with exit code $($proc.ExitCode)"
    }
}

$sqlInstances = Get-SqlInstanceMap
# Analysis Services and Reporting Services instances, of any name, use the shared
# components too
$otherSqlInst = @($sqlInstances.Keys | Where-Object { $_ -ne $instUpper }).Count -gt 0 -or
    (Get-SqlInstanceMap 'OLAP').Count -gt 0 -or (Get-SqlInstanceMap 'RS').Count -gt 0

# The VIDA instance is removed through SQL Server setup, which also drops the SQL Server
# entries in Programs and Features. Runs before the loop below, which removes the setup
# support MSI that Setup Bootstrap\SQLServer2014\setup.exe belongs to.
$sqlRemoved = $false
$sqlInstanceLeft = $false
$sqlRemovalFailed = $false
$vidaInst = $sqlInstances[$instUpper]
if ($vidaInst -and $vidaInst.Id -notlike 'MSSQL12.*') {
    $sqlInstanceLeft = $true
    Write-Warn "SQL Server instance $instUpper ($($vidaInst.Id)) is not SQL Server 2014 - remove it from Programs and Features"
} elseif ($vidaInst) {
    # ConfigurationState lists the instance's MSI features, 1 = installed and configured;
    # without it, assume what SQL Express installs by default
    $instState = Get-ItemProperty "$($vidaInst.Root)\$($vidaInst.Id)\ConfigurationState" -ErrorAction SilentlyContinue
    $features = @('SQLENGINE')
    if (-not $instState -or $instState.SQL_Replication_Core_Inst -eq 1) { $features += 'REPLICATION' }
    if ($instState -and $instState.SQL_FullText_Adv -eq 1) { $features += 'FULLTEXT' }
    $featureList = $features -join ','

    # Setup Bootstrap sits in the Program Files of the SQL Server build (x64 or x86)
    $setupCandidates = @()
    foreach ($regPath in $uninstallPaths) {
        $arp = Get-ItemProperty ($regPath -replace '\*$', 'Microsoft SQL Server SQLServer2014') -ErrorAction SilentlyContinue
        if ($arp -and $arp.UninstallString -match '^"?([^"]+\\SQLServer2014)\\') {
            $setupCandidates += "$($Matches[1])\setup.exe"
        }
    }
    foreach ($pf in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ($pf) { $setupCandidates += "$pf\Microsoft SQL Server\120\Setup Bootstrap\SQLServer2014\setup.exe" }
    }
    $sqlSetup = $setupCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    $sqlSetupIsPackage = -not $sqlSetup
    if (-not $sqlSetup) {
        # Uninstalls by older versions of this script removed Setup Bootstrap; the Express
        # package passes the arguments on to its own setup.exe, as in step 2 of install
        Write-Info 'SQL Server 2014 setup not found in Setup Bootstrap - using the SQL Server Express package'
        try {
            $sqlSetup = Get-SqlExpressPackage
        } catch {
            Write-Warn "Could not get the SQL Server Express package: $_"
        }
    }

    $sqlFailure = $null
    $ps2Missing = $false
    if (-not $sqlSetup) {
        $sqlFailure = 'neither SQL Server 2014 setup nor the SQL Server Express package is available'
    } else {
        # Setup needs PowerShell 2.0 for the removal as well; Windows may have been
        # upgraded to 24H2+ since the install
        try {
            Install-Ps2Engine
        } catch {
            $ps2Missing = $true
            Write-Warn "Could not add PowerShell 2.0: $_"
        }
        Write-Info "Uninstalling: SQL Server instance $instUpper ($featureList)"
        Write-Info 'This may take several minutes...'
        try {
            # /Q, not /QUIET: the Express package hangs on /QUIET before setup starts (seen
            # on Windows 7 x86); setup.exe takes either
            $setupArgs = "/ACTION=Uninstall /FEATURES=$featureList /INSTANCENAME=$instUpper /Q /HIDECONSOLE"
            $proc = if ($sqlSetupIsPackage) {
                Invoke-SqlExpressPackage $sqlSetup $setupArgs
            } else {
                Start-Process -FilePath $sqlSetup -Wait -PassThru -ArgumentList $setupArgs
            }
            if (@(0, 3010) -notcontains $proc.ExitCode) {
                $sqlFailure = "SQL Server setup failed with exit code $($proc.ExitCode)"
            } elseif ((Get-SqlInstanceMap).ContainsKey($instUpper)) {
                $sqlFailure = 'SQL Server setup finished but the instance is still registered'
            }
        } catch {
            $sqlFailure = "Could not run SQL Server setup: $_"
        }
    }
    if ($sqlFailure) {
        $sqlInstanceLeft = $true
        $sqlRemovalFailed = $true
        Write-Warn "SQL Server instance $instUpper was not removed: $sqlFailure"
        if ($sqlSetup) {
            $pf = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
            Write-Warn "  Setup log: $pf\Microsoft SQL Server\120\Setup Bootstrap\Log\Summary.txt"
        }
        if ($ps2Missing) {
            Write-Warn '  PowerShell 2.0, which SQL Server 2014 setup requires, is missing and could not be added (see above).'
        }
        Write-Warn '  Its directories and all SQL Server components are kept; fix the cause and run uninstall.cmd again.'
    } else {
        $sqlRemoved = $true
        Write-OK "SQL Server instance $instUpper removed"
    }
}

if ($sqlRemovalFailed) {
    Write-Info 'Keeping all SQL Server components so the uninstall can be retried'
} elseif ($sqlInstanceLeft) {
    Write-Info "Keeping all SQL Server components: SQL Server instance $instUpper stays installed"
} elseif ($otherSqlInst) {
    Write-Info 'Other SQL Server instances (database engine, Analysis Services or Reporting Services) detected - keeping shared SQL 2014 components'
    $patterns += "SQL Server.*$instUpper"
} else {
    $patterns += "SQL Server.*$instUpper"
    $patterns += $sqlSharedPatterns
}

$vidaRegistrations = @()
foreach ($regPath in $uninstallPaths) {
    $apps = Get-ItemProperty $regPath -ErrorAction SilentlyContinue
    foreach ($app in $apps) {
        $name = $app.DisplayName
        if (-not $name) { continue }
        $match = $false
        foreach ($pattern in $patterns) {
            if ($name -match $pattern) { $match = $true; break }
        }
        if (-not $match) { continue }

        if ($app.WindowsInstaller -eq 1 -or $app.UninstallString -match '^\s*"?msiexec') {
            # MSI entries are keyed by their product code
            $guid = if ($app.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$') { $app.PSChildName }
                    else { ([regex]'\{[^}]+\}').Match("$($app.UninstallString)").Value }
            if ($guid) {
                Invoke-Uninstall -Name $name -FilePath msiexec -Arguments "/x $guid /quiet /norestart"
                continue
            }
        }
        if ($app.QuietUninstallString) {
            $qs = $app.QuietUninstallString.Trim()
            if ($qs -match '^"([^"]+)"\s*(.*)$') {
                $qExe = $Matches[1]; $qArgs = $Matches[2].Trim()
            } elseif ($qs -match '^(\S+)\s*(.*)$') {
                $qExe = $Matches[1]; $qArgs = $Matches[2].Trim()
            } else {
                Write-Warn "Skipping $($name): malformed uninstall string: $qs"
                continue
            }
            Invoke-Uninstall -Name $name -FilePath $qExe -Arguments $qArgs
        } elseif ($app.PSChildName -like 'Microsoft SQL Server*') {
            if ($sqlRemoved) {
                Write-Info "Skipping: $name (managed by SQL Server setup)"
            } else {
                Write-Warn "Left in Programs and Features: $name (no SQL Server instance $instUpper was found to remove through SQL Server setup)"
            }
        } elseif ($name -match '^VIDA$' -and
                  $app.UninstallString -match '^"?([^"]*\\InstallShield Installation Information\\\{[^}\\]+\})\\') {
            # InstallShield's uninstaller cannot run unattended without a recorded
            # response file; the files go in step 3, the registration in step 4
            $vidaRegistrations += @{ Name = $name; Key = $app.PSPath; Dir = $Matches[1] }
            Write-Info "Skipping: $name (no silent uninstaller - removed manually below)"
        } else {
            Write-Warn "Not uninstalled: $name (no silent uninstall command) - remove it from Programs and Features"
        }
    }
}

# SQL Server RsFx driver (can block other uninstalls)
if (-not $sqlInstanceLeft -and -not $otherSqlInst -and
    @($uninstallPaths | Where-Object { Test-Path -LiteralPath ($_ -replace '\*$', $rsFxProductCode) }).Count -gt 0) {
    Invoke-Uninstall -Name 'SQL Server RsFx driver' -FilePath msiexec -Arguments "/x $rsFxProductCode /quiet /norestart"
}

# Still installed means another instance (or the VIDA instance that could not be
# removed) uses them
foreach ($svc in $sharedSqlRunning) {
    if (Get-Service -Name $svc -ErrorAction SilentlyContinue) {
        $s = Start-Service $svc -PassThru -ErrorAction SilentlyContinue
        if ($s -and $s.Status -eq 'Running') {
            Write-Info "Restarted: $svc"
        } else {
            Write-Warn "Could not restart: $svc"
        }
    }
}

# PowerShell 2.0 engine the installer added back for SQL Server 2014 setup. Removed
# here because step 3 deletes the extracted package GacRemove needs. Whatever keeps it
# leaves its state values in place, so a later uninstall still removes it.
$installerState = Get-InstallerState
if ($installerState.ContainsKey('AddedPowerShell2')) {
    # Setup of SQL Server 2012 (version 11) and 2014 (12) needs PowerShell 2.0; that of
    # 2008 (10) and 2008 R2 (10_50) lists Windows PowerShell as a prerequisite. Analysis
    # Services and Reporting Services instances without a database engine go through the
    # same setup.
    $sqlLeft = @(foreach ($kind in @('SQL', 'OLAP', 'RS')) {
        (Get-SqlInstanceMap $kind).Values | ForEach-Object { $_.Id } |
            Where-Object { $_ -match '^MS(SQL|AS|RS)(10|10_50|11|12)\.' }
    })
    if ($sqlLeft.Count -gt 0) {
        Write-Info "Keeping the PowerShell 2.0 engine for the remaining instances ($($sqlLeft -join ', ')): SQL Server 2008 to 2014 setup lists it as a prerequisite (2012 and 2014 cannot repair or remove an instance without it)"
    } else {
        try {
            # The registration goes only together with all assemblies, so a failed
            # removal keeps the registration and its record for the next attempt
            $ps2Left = @()
            if (Get-Ps2Package) {
                # Without a recorded locale, every language's resources the package has
                $ps2Assemblies = @(Get-Ps2Assemblies $installerState['Ps2Locale'])
                $gacPaths = @($ps2Assemblies | ForEach-Object { Get-Clr2GacPath $_ })
                $wasInGac = @($gacPaths | ForEach-Object { Test-Path -LiteralPath $_ })
                $publish = New-GacPublisher
                foreach ($asm in $ps2Assemblies) { $publish.GacRemove($asm) }
                $removedCount = 0
                for ($i = 0; $i -lt $gacPaths.Count; $i++) {
                    if (Test-Path -LiteralPath $gacPaths[$i]) {
                        $ps2Left += $gacPaths[$i]
                    } elseif ($wasInGac[$i]) {
                        $removedCount++
                    }
                }
                Write-Info "Removed $removedCount PowerShell 2.0 assemblies from the GAC"
            } else {
                $ps2Left += 'all of its assemblies (the package ps2DLC.zip is not available)'
            }
            if ($ps2Left.Count -gt 0) {
                Write-Warn 'Could not remove the PowerShell 2.0 engine completely, still in the GAC:'
                foreach ($item in $ps2Left) { Write-Warn "  $item" }
                Write-Warn '  Its registration is kept along with them; run uninstall.cmd again to retry.'
            } else {
                $hklm = Open-LocalMachine
                try {
                    $psKey = $hklm.OpenSubKey($Script:Ps2RegPath, $true)
                    if ($null -ne $psKey) {
                        try {
                            $psKey.DeleteSubKeyTree('PowerShellEngine', $false)
                            if ($installerState.ContainsKey('AddedPowerShell2Install')) {
                                $psKey.DeleteValue('Install', $false)
                            } elseif ($installerState.ContainsKey('PrevPowerShell2Install')) {
                                $stateKey = $hklm.OpenSubKey($Script:StateKeyPath)
                                try { $prevKind = $stateKey.GetValueKind('PrevPowerShell2Install') } finally { $stateKey.Close() }
                                $psKey.SetValue('Install', $installerState['PrevPowerShell2Install'], $prevKind)
                            }
                        } finally { $psKey.Close() }
                    }
                } finally { $hklm.Close() }
                Write-Info "Removed: PowerShell 2.0 engine registration (HKLM\$($Script:Ps2RegPath)\PowerShellEngine)"
                Remove-InstallerState @('AddedPowerShell2', 'AddedPowerShell2Install', 'PrevPowerShell2Install', 'Ps2Locale')
            }
        } catch {
            Write-Warn "Could not fully remove the PowerShell 2.0 engine: $_"
        }
    }
}

# ---- Step 3: Clean directories ----
Write-Step '3/6' 'Cleaning directories'

$vidaSaveDir = Get-VIDASettingValue 'target.vidasave.dir' 'C:\VIDASave'

$dirs = @(
    $Script:VIDAHome
    $Script:VIDAInstallDir
    $vidaSaveDir
    "$env:ProgramFiles\DiCE"
    "${env:ProgramFiles(x86)}\DiCE"
    "${env:ProgramFiles(x86)}\Volvo"
    "${env:ProgramFiles(x86)}\Volvo Cars"
    "${env:ProgramFiles(x86)}\ITEDO Software"
    "$env:LOCALAPPDATA\VIDA"
    "$env:APPDATA\ITEDO"
    "$env:ProgramFiles\Java\jdk1.7.0_80"
)

# On older Windows (seen on Windows 7 with Security Essentials running), Remove-Item
# -Recurse can leave empty folders behind while deletes complete; retry briefly
function Remove-DirectoryTree([string]$Path) {
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if ($attempt -gt 1) { Start-Sleep -Seconds 2 }
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $Path)) { return }
    }
    Write-Warn "Could not remove: $Path"
}

# Remove SQL Server directories for the VIDA instance
foreach ($root in @("$env:ProgramFiles\Microsoft SQL Server", "${env:ProgramFiles(x86)}\Microsoft SQL Server")) {
    if (-not (Test-Path $root)) { continue }
    foreach ($sub in (Get-ChildItem $root -Directory -ErrorAction SilentlyContinue)) {
        if ($sub.Name -match "^(MSSQL|MSAS|MSRS)12\.$([regex]::Escape($instUpper))$") {
            # Without its directory a still registered instance cannot start, and
            # install.cmd would take it as installed
            if ($sqlInstanceLeft) {
                Write-Warn "Keeping: $($sub.FullName) (SQL Server instance $instUpper is still installed)"
                continue
            }
            Write-Info "Removing: $($sub.FullName)"
            Remove-DirectoryTree $sub.FullName
        }
    }
    # The root also holds shared files of other SQL Server versions and tools
    # (LocalDB, SSMS, client SDKs); remove it only if nothing but empty folders is left
    # and the whole tree could be scanned
    $scanErrors = $null
    $anyFile = Get-ChildItem $root -Recurse -File -Force -ErrorAction SilentlyContinue -ErrorVariable scanErrors |
        Select-Object -First 1
    if ($scanErrors) {
        Write-Info "Keeping: $root (could not scan all of it)"
    } elseif (-not $anyFile) {
        Write-Info "Removing: $root (empty)"
        Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

foreach ($dir in $dirs) {
    if (Test-Path $dir) {
        # Holds the SQL Server Express package a retry may need
        if ($sqlRemovalFailed -and $dir -eq $Script:VIDAInstallDir) {
            Write-Warn "Keeping: $dir (needed to retry the SQL Server instance removal)"
            continue
        }
        Write-Info "Removing: $dir"
        Remove-DirectoryTree $dir
    }
}

# cgmopenbho DLL
$cgmDll = "$env:SystemRoot\SysWOW64\cgmopenbho.dll"
if (Test-Path $cgmDll) {
    Start-Process regsvr32 -ArgumentList "/s /u `"$cgmDll`"" -Wait -ErrorAction SilentlyContinue
    Remove-Item $cgmDll -Force -ErrorAction SilentlyContinue
    Remove-Item "$env:SystemRoot\SysWOW64\cgmopenbho.cfg" -Force -ErrorAction SilentlyContinue
    Write-Info 'Removed cgmopenbho'
}

# ---- Step 4: Clean registry ----
Write-Step '4/6' 'Cleaning registry'

$regKeys = @(
    'HKLM:\SOFTWARE\Wow6432Node\Ford Motor Company'
    'HKLM:\SOFTWARE\Wow6432Node\ITEDO Software'
    'HKLM:\SOFTWARE\Wow6432Node\PassThruSupport.04.04'
    'HKLM:\SOFTWARE\Wow6432Node\Volvo Cars'
)
foreach ($key in $regKeys) {
    if (Test-Path $key) {
        Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
        Write-Info "Removed: $key"
    }
}

# VIDA's Programs and Features entry and InstallShield uninstaller cache, once its
# files are gone
foreach ($reg in $vidaRegistrations) {
    if (Test-Path $Script:VIDAHome) {
        Write-Warn "Keeping the $($reg.Name) entry in Programs and Features: $($Script:VIDAHome) could not be removed"
        continue
    }
    Remove-Item -LiteralPath $reg.Dir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $reg.Key -Recurse -Force -ErrorAction SilentlyContinue
    if ((Test-Path -LiteralPath $reg.Key) -or (Test-Path -LiteralPath $reg.Dir)) {
        Write-Warn "Could not fully remove the $($reg.Name) entry from Programs and Features ($($reg.Key), $($reg.Dir))"
    } else {
        Write-Info "Removed: $($reg.Name) from Programs and Features ($($reg.Dir))"
    }
}

# SQL client aliases from install step 2, unless something else changed them
$aliases = Get-SqlClientAliases
foreach ($view in $Script:SqlAliasViews) {
    $where = "HKLM\$($Script:SqlAliasKeyPath)"
    if ($Script:Is64Bit) { $where += " ($($view -replace 'Registry', '')-bit view)" }
    $hklm = Open-LocalMachine $view
    try {
        $key = $hklm.OpenSubKey($Script:SqlAliasKeyPath, $true)
        if ($null -eq $key) { continue }
        $removedAlias = $false
        try {
            foreach ($name in $aliases.Keys) {
                if ($key.GetValue($name) -ceq $aliases[$name]) {
                    $key.DeleteValue($name)
                    $removedAlias = $true
                    Write-Info "Removed: SQL client alias $name ($where)"
                }
            }
            $aliasKeyEmpty = $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0
        } finally { $key.Close() }
        if ($removedAlias -and $aliasKeyEmpty) {
            $hklm.DeleteSubKey($Script:SqlAliasKeyPath, $false)
            Write-Info "Removed: $where (empty)"
        }
    } finally { $hklm.Close() }
}

# EnableIEHosting
foreach ($path in @(
    'HKLM:\SOFTWARE\Microsoft\.NETFramework'
    'HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework'
)) {
    if (Test-Path $path) {
        Remove-ItemProperty -Path $path -Name EnableIEHosting -ErrorAction SilentlyContinue
    }
}

# Compatibility flags
$layersPath = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
if (Test-Path $layersPath) {
    $props = Get-ItemProperty $layersPath -ErrorAction SilentlyContinue
    foreach ($prop in $props.PSObject.Properties) {
        if ($prop.Name -match 'VIDA|Vida_dvdheader') {
            Remove-ItemProperty -Path $layersPath -Name $prop.Name -ErrorAction SilentlyContinue
            Write-Info "Removed compat flag: $($prop.Name)"
        }
    }
}

# ---- Step 5: Clean environment variables ----
Write-Step '5/6' 'Cleaning environment variables'

foreach ($var in @('VIDA_HOME', 'VIDA_LANGUAGE', 'VIDA_LANGUAGES')) {
    $val = [Environment]::GetEnvironmentVariable($var, 'Machine')
    if ($val) {
        [Environment]::SetEnvironmentVariable($var, $null, 'Machine')
        Write-Info "Removed: $var"
    }
}

# SQL Server assembly override (DEVPATH + developmentMode); best effort, the rest
# of the cleanup still runs if this fails
try {
    Disable-SqlSmoDevPath
} catch {
    Write-Warn "Could not revert the DEVPATH / machine.config changes: $_"
}

# ---- Step 6: Clean firewall rules ----
Write-Step '6/6' 'Cleaning firewall rules'

foreach ($name in @('VIDA - java.exe', 'VIDA - javaw.exe',
                     'VIDA - SQL Server', 'VIDA - SQL Browser')) {
    netsh advfirewall firewall delete rule name="$name" 2>&1 | Out-Null
}
Write-OK 'Firewall rules removed'

# Shortcuts created by step 6
$desktopPath = [Environment]::GetFolderPath('CommonDesktopDirectory')
foreach ($shortcut in @(
    (Join-Path $desktopPath 'VIDA Monitor.lnk')
    (Join-Path $desktopPath 'VIDA.lnk')
    (Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'VIDA.lnk')
)) {
    if (Test-Path -LiteralPath $shortcut) {
        Remove-Item -LiteralPath $shortcut -Force
        Write-Info "Removed: $shortcut"
    }
}

Write-Host ''
Write-Host '============================================' -ForegroundColor Green
Write-Host '  Cleanup complete' -ForegroundColor Green
Write-Host '============================================' -ForegroundColor Green
Write-Host ''
Write-Info 'Reboot recommended before reinstalling.'
Write-Host ''

$choice = Read-Host 'Reboot now? (Y/N)'
if ($choice -eq 'Y' -or $choice -eq 'y') {
    Restart-Computer
}
