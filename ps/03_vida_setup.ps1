. "$PSScriptRoot\_common.ps1"

Write-Step '3/6' 'VIDA 2014D Setup'

# Before anything that can skip or fail this step, so re-running repairs a broken
# override as early as possible. alba.exe (run by setup) needs it too; this also sets
# $env:DEVPATH for it.
Enable-SqlSmoDevPath

# Skip if already installed
if (Test-Path "$Script:VIDAHome\jboss") {
    Write-OK 'VIDA appears already installed'
    return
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
Write-Host '  Exit VIDA Monitor from the system tray' -ForegroundColor White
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

# Launch setup with __compat_layer env var (belt-and-suspenders with registry method)
Write-Info "Starting $setupPath ..."
$env:__compat_layer = 'WIN7RTM'
try {
    $proc = Start-Process -FilePath $setupPath -Wait -PassThru
} finally {
    Remove-Item Env:\__compat_layer -ErrorAction SilentlyContinue
}
if ($proc.ExitCode -ne 0) {
    Write-Warn "Setup exited with code $($proc.ExitCode)"
}

if (-not (Test-Path $Script:VIDAHome)) {
    throw "VIDA directory ($($Script:VIDAHome)) not found. Installation may have failed."
}

Write-OK 'VIDA setup completed'
