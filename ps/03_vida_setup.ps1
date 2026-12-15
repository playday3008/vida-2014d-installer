. "$PSScriptRoot\_common.ps1"

Write-Step '3/6' 'VIDA 2014D Setup'

# Before anything that can skip or fail this step, so re-running repairs a broken
# override as early as possible. alba.exe (run by setup) needs it too; this also sets
# $env:DEVPATH for it.
Enable-SqlSmoDevPath

# Skip only once setup has attached the databases: a failed or cancelled setup
# also leaves the VIDA directory behind
$vidaDb = Test-VIDADatabase
if ($null -eq $vidaDb) {
    throw "SQL Server instance $($Script:SqlLocalServer) is not reachable, so the installer cannot tell whether VIDA is installed.`nStart the $($Script:SqlServiceName) service (and set it to Automatic if it is disabled), then re-run."
}
if ($vidaDb) {
    Write-OK 'VIDA already installed (AccessServer database attached)'
    return
}
if (Test-Path $Script:VIDAHome) {
    Write-Warn "$($Script:VIDAHome) exists but the VIDA databases are not attached - running VIDA setup again"
}

# A link from step 4 of an earlier run would make setup install its bundled JDK
# into the JDK 7u80 directory. DirectoryInfo sees the link itself (dangling too);
# the non-recursive Delete() removes only the link.
$vidaJdk = New-Object IO.DirectoryInfo (Join-Path $Script:VIDAHome 'jdk')
if ($vidaJdk.Exists -and ($vidaJdk.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    $vidaJdk.Delete()
    Write-Info "Removed the $($vidaJdk.FullName) link left by a previous run (step 4 recreates it)"
}

# Find DVD (may already be cached from preflight)
$dvdDrive = Find-VIDAMedia
if (-not $dvdDrive) {
    throw "VIDA installation media not found.`nLooking for: $($Script:SetupRelPath)`nInsert the VIDA DVD or mount the ISO and re-run."
}

$setupPath = "$dvdDrive\$($Script:SetupRelPath)"
Write-OK "Found VIDA media on $dvdDrive"

# Set Win7 compatibility mode (Windows 8+)
$ver = [Version](Get-WmiInstance Win32_OperatingSystem).Version
if ($ver.Major -gt 6 -or ($ver.Major -eq 6 -and $ver.Minor -ge 2)) {
    Write-Info 'Setting Windows 7 compatibility mode on setup.exe...'
    $regPath = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    if (-not (Test-Path $regPath)) {
        New-Item -Path $regPath -Force | Out-Null
    }
    Set-ItemProperty -Path $regPath -Name $setupPath -Value '~ WIN7RTM'
    Write-OK 'Compatibility mode set'
}

# EnableIEHosting registry keys (required for DICE COM control in IE)
Write-Info 'Setting EnableIEHosting registry keys...'
foreach ($p in @(
    'HKLM:\SOFTWARE\Microsoft\.NETFramework'
    'HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework'
)) {
    if (Test-Path $p) {
        Set-ItemProperty -Path $p -Name EnableIEHosting -Value 1 -Type DWord
    }
}
Write-OK 'EnableIEHosting set'

Write-Host ''
Write-Host '============================================' -ForegroundColor White
Write-Host '  VIDA Setup will now launch.' -ForegroundColor White
Write-Host '' -ForegroundColor White
Write-Host '  When prompted:' -ForegroundColor White
Write-Host '    - Install type: VIDA All-in-One' -ForegroundColor White
Write-Host '    - Select language(s) you need' -ForegroundColor White
Write-Host '    - Destination: leave default (C:\VIDA\)' -ForegroundColor White
Write-Host '    - Accept License Agreement' -ForegroundColor White
Write-Host '' -ForegroundColor White
Write-Host '  VIDA Configurator: leave "Internet", Save, Close' -ForegroundColor White
Write-Host '  Reboot prompt: select NO' -ForegroundColor White
Write-Host '  VIDA Monitor: leave it running, the installer closes it' -ForegroundColor White
Write-Host '' -ForegroundColor White
Write-Host '============================================' -ForegroundColor White

Wait-ForKey 'Press any key to launch VIDA setup...'

# Patch Compinfo.ini for low-resource VMs (lower RAM/disk requirements)
# Only works if media is writable (copied to disk, not mounted ISO)
$compInfo = "$dvdDrive\Install\DVD\Vida_dvdheader\Compinfo.ini"
if (Test-Path $compInfo) {
    try {
        $reader = New-Object IO.StreamReader($compInfo, $true)
        $content = $reader.ReadToEnd()
        $enc = $reader.CurrentEncoding
        $reader.Close()
    } catch {
        $content = $null
    }
    if ($content -and $content -match 'Win7MinValue=\d') {
        try {
            $content = $content -replace '(?m)^(Win7MinValue=)\d+', '${1}512'
            $content = $content -replace '(?m)^(Win7Recommend=)\d+', '${1}1048576'
            [IO.File]::WriteAllText($compInfo, $content, $enc)
            Write-OK 'Compinfo.ini patched (low-resource VM mode)'
        } catch {
            Write-Info 'Compinfo.ini is read-only (mounted ISO). Skipping VM patch.'
        }
    }
}

# An earlier run's jboss says nothing about whether this one completed
$jbossDir = Join-Path $Script:VIDAHome 'jboss'
$jbossExisted = Test-Path $jbossDir

# Launch setup with __compat_layer env var (belt-and-suspenders with registry method)
Write-Info "Starting $setupPath ..."
$env:__compat_layer = 'WIN7RTM'
try {
    $proc = Start-Process -FilePath $setupPath -PassThru
} finally {
    Remove-Item Env:\__compat_layer -ErrorAction SilentlyContinue
}

# Setup is a chain of processes, each exiting once it has started the next: the
# InstallShield setup.exe copies itself to %TEMP%\{GUID}\ and runs from there, and the
# VIDA setup.exe and alba.exe on the media run once per language. Start-Process -Wait
# would also wait for the JBoss consoles VidaMonitor leaves behind, which never exit.
# The %TEMP% copies are matched by their {GUID} folder rather than the temp root, whose
# 8.3 and long forms can differ between %TEMP% and ExecutablePath.
$mediaRoot = "$dvdDrive\"
function Get-VidaSetupProcessPaths {
    foreach ($p in (Get-WmiInstance -ClassName Win32_Process -Filter "Name='setup.exe' OR Name='alba.exe'")) {
        $path = $p.ExecutablePath
        if (-not $path) { continue }
        if ($path.StartsWith($mediaRoot, [StringComparison]::OrdinalIgnoreCase) -or
            $path -match '\\\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}\\setup\.exe$') {
            $path
        }
    }
}

# Several quiet polls in a row, to bridge the hand-over from one process to the next
Write-Info 'Waiting for VIDA setup to finish...'
$quietPolls = 0
$polls = 0
$wmiFailures = 0
while ($quietPolls -lt 3) {
    Start-Sleep -Seconds 3
    $polls++
    try {
        $paths = @(Get-VidaSetupProcessPaths)
        $wmiFailures = 0
        $running = (-not $proc.HasExited) -or ($paths.Count -gt 0)
    } catch {
        # A failed WMI query says nothing about whether setup has finished
        $wmiFailures++
        if ($wmiFailures -ge 5) {
            Write-Warn "Cannot list running processes through WMI ($($_.Exception.Message)) - waiting for the launched setup.exe only"
            $proc.WaitForExit()
            # It hands over to its %TEMP% copy and exits long before setup is done
            Wait-ForKey 'Press any key once VIDA setup has finished...'
            break
        }
        $paths = @()
        $running = $true
    }
    if ($running) { $quietPolls = 0 } else { $quietPolls++ }
    # Every 5 minutes, so a stray installer keeping this loop alive can be found
    if ($running -and $polls % 100 -eq 0 -and $paths.Count -gt 0) {
        Write-Info "Still waiting for: $($paths -join ', ')"
    }
}

# Setup leaves VidaMonitor and its JBoss consoles running; VidaMonitor starts again
# at logon
Write-Info 'Closing VIDA Monitor and JBoss started by setup...'
Stop-VidaProcesses

# Setup exits with 0 and leaves its log directory behind even when cancelled;
# only a real install creates jboss. On a re-run over a failed install jboss is already
# there, so only the databases tell.
$vidaDb = Test-VIDADatabase
if (-not $vidaDb) {
    if (-not (Test-Path $jbossDir) -or ($jbossExisted -and $vidaDb -eq $false)) {
        throw "VIDA setup was cancelled or did not complete.`nCheck the setup logs in $($Script:VIDAHome)\System\Log, then re-run install.cmd."
    }
    if ($null -eq $vidaDb) {
        Write-Warn "Could not check whether the VIDA databases are attached. Make sure the $($Script:SqlServiceName) service is running, then re-run the installer to verify."
    } else {
        Write-Warn "VIDA databases are not attached yet. If VIDA does not work after the reboot, check the setup logs in $($Script:VIDAHome)\System\Log and re-run the installer."
    }
}

Write-OK 'VIDA setup completed'
