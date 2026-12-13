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
    "SQL Server.*$instUpper"
    'SQL Server.*2014.*Native'
    'SQL Server.*2014.*Setup'
    'SQL Server Browser'
    'SQL Server.*VSS'
    'Java SE Development Kit 7'
)

# Include shared SQL 2014 components only if no other instances would be affected
$sqlInstNames = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -ErrorAction SilentlyContinue
$otherSqlInst = $false
if ($sqlInstNames) {
    foreach ($prop in $sqlInstNames.PSObject.Properties) {
        if ($prop.Name -like 'PS*') { continue }
        if ($prop.Name -ne $instUpper) { $otherSqlInst = $true; break }
    }
}
if (-not $otherSqlInst) {
    $patterns += 'Microsoft SQL Server 2014'
} else {
    Write-Info 'Other SQL instances detected - keeping shared SQL 2014 components'
}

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

        Write-Info "Uninstalling: $name"
        try {
            if ($app.UninstallString -match '\{[^}]+\}') {
                $guid = ([regex]'\{[^}]+\}').Match($app.UninstallString).Value
                $proc = Start-Process msiexec -ArgumentList "/x $guid /quiet /norestart" `
                    -Wait -PassThru -ErrorAction SilentlyContinue
            } elseif ($app.QuietUninstallString) {
                $qs = $app.QuietUninstallString.Trim()
                if ($qs -match '^"([^"]+)"\s*(.*)$') {
                    $qExe = $Matches[1]; $qArgs = $Matches[2].Trim()
                } elseif ($qs -match '^(\S+)\s*(.*)$') {
                    $qExe = $Matches[1]; $qArgs = $Matches[2].Trim()
                } else {
                    Write-Warn "  Skipping malformed uninstall string: $qs"
                    continue
                }
                $spArgs = @{ FilePath = $qExe; Wait = $true; PassThru = $true; ErrorAction = 'SilentlyContinue' }
                if ($qArgs) { $spArgs.ArgumentList = $qArgs }
                $proc = Start-Process @spArgs
            }
        } catch {
            Write-Warn "  Could not uninstall: $_"
        }
    }
}

# SQL Server RsFx driver (can block other uninstalls)
Start-Process msiexec -ArgumentList '/x {8FB7A1C3-87C4-4933-BE1D-6372CAF6A72E} /quiet' `
    -Wait -ErrorAction SilentlyContinue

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

# Remove SQL Server directories for the VIDA instance
foreach ($root in @("$env:ProgramFiles\Microsoft SQL Server", "${env:ProgramFiles(x86)}\Microsoft SQL Server")) {
    if (-not (Test-Path $root)) { continue }
    foreach ($sub in (Get-ChildItem $root -Directory -ErrorAction SilentlyContinue)) {
        if ($sub.Name -match "MSSQL12.*\.$instUpper|MSAS12.*\.$instUpper|MSRS12.*\.$instUpper") {
            Write-Info "Removing: $($sub.FullName)"
            Remove-Item $sub.FullName -Recurse -Force -ErrorAction SilentlyContinue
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
        Write-Info "Removing: $dir"
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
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

# Desktop shortcut
$desktopPath = [Environment]::GetFolderPath('CommonDesktopDirectory')
$shortcut = Join-Path $desktopPath 'VIDA Monitor.lnk'
if (Test-Path $shortcut) {
    Remove-Item $shortcut -Force
    Write-Info 'Desktop shortcut removed'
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
