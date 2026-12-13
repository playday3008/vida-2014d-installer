. "$PSScriptRoot\_common.ps1"

Write-Step '6/6' 'Post-installation configuration'

# Step 3 applies it first thing on every run; checked again once VIDA setup has run
Write-Info 'Verifying SQL Server assembly override (DEVPATH)...'
Enable-SqlSmoDevPath

# EnableIEHosting (re-apply in case Windows Update removed them)
Write-Info 'Verifying EnableIEHosting registry keys...'
foreach ($path in @(
    'HKLM:\SOFTWARE\Microsoft\.NETFramework'
    'HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework'
)) {
    if (Test-Path $path) {
        Set-ItemProperty -Path $path -Name EnableIEHosting -Value 1 -Type DWord `
            -ErrorAction SilentlyContinue
    }
}
Write-OK 'EnableIEHosting OK'

# Firewall rules for Java
Write-Info 'Configuring firewall rules for Java...'
$javaExe  = Join-Path $Script:VIDAHome 'jdk\bin\java.exe'
$javawExe = Join-Path $Script:VIDAHome 'jdk\bin\javaw.exe'

foreach ($exe in @($javaExe, $javawExe)) {
    if (Test-Path $exe) {
        $ruleName = "VIDA - $(Split-Path -Leaf $exe)"
        netsh advfirewall firewall delete rule name="$ruleName" 2>&1 | Out-Null
        netsh advfirewall firewall add rule `
            name="$ruleName" dir=in action=allow `
            program="$exe" enable=yes profile=any 2>&1 | Out-Null
    }
}
Write-OK 'Firewall rules set'

# Firewall rules for SQL Server (binaries resolved from the VIDA instance's services)
$sqlExe = Get-ServiceExePath $Script:SqlServiceName
if ($sqlExe -and (Test-Path $sqlExe)) {
    $ruleName = 'VIDA - SQL Server'
    netsh advfirewall firewall delete rule name="$ruleName" 2>&1 | Out-Null
    netsh advfirewall firewall add rule `
        name="$ruleName" dir=in action=allow `
        program="$sqlExe" enable=yes profile=any 2>&1 | Out-Null
} else {
    Write-Warn "sqlservr.exe for service $($Script:SqlServiceName) not found - skipping its firewall rule"
}

$browserExe = Get-ServiceExePath 'SQLBrowser'
if ($browserExe -and (Test-Path $browserExe)) {
    $ruleName = 'VIDA - SQL Browser'
    netsh advfirewall firewall delete rule name="$ruleName" 2>&1 | Out-Null
    netsh advfirewall firewall add rule `
        name="$ruleName" dir=in action=allow `
        program="$browserExe" enable=yes profile=any 2>&1 | Out-Null
}
Write-OK 'SQL firewall rules set'

# Disable unnecessary auto-start items
Write-Info 'Disabling unnecessary auto-start items...'
$startupPaths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
)

# Collect entries to disable: match by value name or executable path
$toDisable = @()
$hasAdobe = $false
$hasJava  = $false
foreach ($regPath in $startupPaths) {
    if (-not (Test-Path $regPath)) { continue }
    $props = Get-ItemProperty $regPath -ErrorAction SilentlyContinue
    foreach ($prop in $props.PSObject.Properties) {
        if ($prop.Name -like 'PS*') { continue }
        $val = "$($prop.Value)"
        if ($prop.Name -match 'eUpdate' -or $val -match '\\eUpdate') {
            $toDisable += @{ Path = $regPath; Name = $prop.Name }
        }
        if ($val -match '\\Adobe\\') { $hasAdobe = $true }
        if ($val -match '\\Java\\' -or $prop.Name -match 'SunJava') { $hasJava = $true }
    }
}

$askItems = @()
if ($hasAdobe) { $askItems += 'Adobe' }
if ($hasJava)  { $askItems += 'Java' }
if ($askItems.Count -gt 0) {
    $choice = Read-Host "  Disable $($askItems -join '/') auto-start? Recommended for VMs (Y/N)"
    if ($choice -eq 'Y' -or $choice -eq 'y') {
        foreach ($regPath in $startupPaths) {
            if (-not (Test-Path $regPath)) { continue }
            $props = Get-ItemProperty $regPath -ErrorAction SilentlyContinue
            foreach ($prop in $props.PSObject.Properties) {
                if ($prop.Name -like 'PS*') { continue }
                $val = "$($prop.Value)"
                if ($val -match '\\Adobe\\' -or $val -match '\\Java\\' -or $prop.Name -match 'SunJava') {
                    $toDisable += @{ Path = $regPath; Name = $prop.Name }
                }
            }
        }
    }
}

foreach ($item in $toDisable) {
    # Write a disabled flag to StartupApproved so Task Manager shows the entry as disabled
    # but the original Run value is preserved for easy re-enable
    $approvedPath = switch -Wildcard ($item.Path) {
        '*WOW6432Node*' { 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
        'HKLM:*'        { 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
        'HKCU:*'        { 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    }
    if ($approvedPath) {
        if (-not (Test-Path $approvedPath)) {
            New-Item -Path $approvedPath -Force | Out-Null
        }
        # 03,00... = disabled per StartupApproved binary format (first byte 03 = disabled, 02 = enabled)
        $disabledBlob = [byte[]](0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
        Set-ItemProperty -Path $approvedPath -Name $item.Name -Value $disabledBlob -Type Binary -ErrorAction SilentlyContinue
    }
    Write-Info "  Disabled: $($item.Name)"
}

# Create VidaMonitor desktop shortcut
$vidaMonitor = Join-Path $Script:VIDAHome 'VidaMonitor.exe'
if (Test-Path $vidaMonitor) {
    $desktopPath = [Environment]::GetFolderPath('CommonDesktopDirectory')
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut("$desktopPath\VIDA Monitor.lnk")
    $shortcut.TargetPath = $vidaMonitor
    $shortcut.WorkingDirectory = $Script:VIDAHome
    $shortcut.Description = 'VIDA 2014D Monitor'
    $shortcut.Save()
    Write-OK 'Desktop shortcut created'
}

# Network access (bind JBoss to all interfaces instead of localhost only)
$standaloneXml = Join-Path $Script:VIDAHome 'jboss\standalone\configuration\standalone.xml'
if (Test-Path $standaloneXml) {
    # Keep the file's encoding: UTF-8 without BOM unless a BOM says otherwise
    $reader = New-Object IO.StreamReader($standaloneXml, (New-Object Text.UTF8Encoding $false), $true)
    $xmlContent = $reader.ReadToEnd()
    $xmlEncoding = $reader.CurrentEncoding
    $reader.Close()
    $oldBind = '<inet-address value="${jboss.bind.address:127.0.0.1}"/>'
    if ($xmlContent -match [regex]::Escape($oldBind)) {
        Write-Host ''
        Write-Info 'VIDA is currently bound to localhost only.'
        Write-Info 'Binding to 0.0.0.0 allows access from other machines on the network.'
        $choice = Read-Host '  Bind VIDA to all interfaces (0.0.0.0)? (Y/N)'
        if ($choice -eq 'Y' -or $choice -eq 'y') {
            $xmlContent = $xmlContent.Replace($oldBind, '<any-ipv4-address/>')
            [IO.File]::WriteAllText($standaloneXml, $xmlContent, $xmlEncoding)
            Write-OK 'Network access enabled (http://<IP>/Vida from other machines)'
        } else {
            Write-OK 'Keeping localhost-only binding'
        }
    }
}

Write-OK 'Post-installation complete'
Write-Host ''
Write-Info 'After reboot:'
Write-Info '  1. Start VIDA Monitor from desktop shortcut'
Write-Info '  2. Wait for green play icon in system tray'
Write-Info '  3. Double-click the tray icon to open VIDA in IE'

$patchedLic   = Join-Path $Script:VIDAHome 'patch\license'
$patchedClass = Join-Path $Script:VIDAHome 'jboss\standalone\deployments\VidaEar.ear\VidaWeb.war\WEB-INF\classes\com\ford\vcc\vida\web\action\LoginAction.class'
if ((Test-Path $patchedLic) -and (Test-Path $patchedClass)) {
    Write-Info '  4. Login: admin (any password works)'
    Write-Info '     Other users: int-<lang>, ame-<lang>, nor-<lang>, eur-<lang>'
} else {
    Write-Info '  4. See VIDA documentation for login credentials'
}
