. "$PSScriptRoot\_common.ps1"

Write-Step '1/6' 'Pre-flight checks'

# Read requirements from VIDA install media (Compinfo.ini) with fallbacks
# DRIVESPACE.Win7Recommend is in KB
$reqDiskKB  = [int](Get-CompInfoValue 'DRIVESPACE.Win7Recommend' 31457280)
$reqDiskGB  = [math]::Ceiling($reqDiskKB / 1048576)
$reqRAM_MB  = [int](Get-CompInfoValue 'RAM.Win7MinValue' 2764)
$reqIE      = Get-CompInfoValue 'INTERNETEXPLORER.Recommend' '9.0'

if ($Script:DVDDrive) {
    Write-Info "VIDA media found on $($Script:DVDDrive)"
    Write-Info "Requirements from Compinfo.ini: disk ${reqDiskGB} GB, RAM ${reqRAM_MB} MB, IE ${reqIE}+"
} else {
    Write-Info "VIDA media not found yet (will check in step 3)"
    Write-Info "Using default requirements: disk ${reqDiskGB} GB, RAM ${reqRAM_MB} MB, IE ${reqIE}+"
}

# Windows version
$os = Get-WmiInstance Win32_OperatingSystem
$ver = [Version]$os.Version
Write-Info "Windows: $($os.Caption) ($($os.Version))"

if ($Script:Is64Bit) {
    Write-OK 'Architecture: x64'
} else {
    Write-OK 'Architecture: x86'
}

# Windows 7 (6.1): require Professional or higher
if ($ver.Major -eq 6 -and $ver.Minor -eq 1) {
    if ($os.Caption -notmatch 'Professional|Enterprise|Ultimate') {
        throw "Windows 7 Professional or higher required. Found: $($os.Caption)"
    }
    Write-OK 'Windows 7 edition OK'
}

# RAM check
$totalRAM_MB = [math]::Floor((Get-WmiInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
if ($totalRAM_MB -lt $reqRAM_MB) {
    Write-Warn "RAM: ${totalRAM_MB} MB (minimum ${reqRAM_MB} MB)"
} else {
    Write-OK "RAM: ${totalRAM_MB} MB - OK"
}

# .NET 3.5
$net35 = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5' `
    -Name Install -ErrorAction SilentlyContinue
if (-not $net35 -or $net35.Install -ne 1) {
    Write-Warn '.NET Framework 3.5 not found. Attempting to enable...'
    $dism = Start-Process dism.exe `
        -ArgumentList '/Online /Enable-Feature /FeatureName:NetFx3 /All /NoRestart' `
        -Wait -PassThru -NoNewWindow
    $net35 = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5' `
        -Name Install -ErrorAction SilentlyContinue
    if (-not $net35 -or $net35.Install -ne 1) {
        throw '.NET 3.5 could not be enabled. Install manually via Windows Features.'
    }
    Write-OK '.NET 3.5 enabled'
} else {
    Write-OK '.NET Framework 3.5 - OK'
}

# .NET 4
$net4 = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' `
    -Name Release -ErrorAction SilentlyContinue
if (-not $net4) {
    throw '.NET Framework 4 is not installed.'
}
Write-OK '.NET Framework 4 - OK'

# PowerShell 2.0 engine for SQL Server 2014 setup. Checked after .NET 3.5 because it
# runs on CLR 2.0, and after .NET 4 because the GAC install goes through it. Installed
# whenever missing, not only before a new SQL Server install: SQL Server setup needs it
# again to repair or remove the instance.
Install-Ps2Engine

# Disk space
$freeGB = [math]::Floor((Get-WmiInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace / 1GB)
if ($freeGB -lt $reqDiskGB) {
    Write-Warn "Low free space on C: ($freeGB GB free, $reqDiskGB GB recommended)"

    # Offer QEMU disk resize if Storage module available (Win8+)
    $canResize = $null -ne (Get-Command Get-Partition -ErrorAction SilentlyContinue)
    if ($canResize) {
        Write-Host ''
        Write-Info 'If running in QEMU/KVM, you can expand the virtual disk and'
        Write-Info 'resize C: from here. Steps:'
        Write-Info '  1. Shut down this VM'
        Write-Info '  2. On the host, run: qemu-img resize <disk.qcow2> +30G'
        Write-Info '  3. Start the VM and re-run this installer'
        Write-Host ''
        $choice = Read-Host '  Already expanded the virtual disk? Resize C: now? (Y/N)'
        if ($choice -eq 'Y' -or $choice -eq 'y') {
            Write-Info 'Running disk resize...'
            & "$PSScriptRoot\99_resize.ps1"

            $freeGB = [math]::Floor((Get-WmiInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace / 1GB)
            if ($freeGB -lt $reqDiskGB) {
                Write-Warn "Still low on space ($freeGB GB free, $reqDiskGB GB recommended)"
            } else {
                Write-OK "Free space after resize: ${freeGB} GB - OK"
            }
        }
    }
} else {
    Write-OK "Free space: ${freeGB} GB - OK"
}

# localhost in hosts file
$hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
$hasLocalhost = Select-String -Path $hostsPath `
    -Pattern '^\s*127\.0\.0\.1\s+.*\blocalhost\b' -Quiet -ErrorAction SilentlyContinue
if (-not $hasLocalhost) {
    Write-Info 'Adding localhost to hosts file...'
    Add-Content $hostsPath "`r`n127.0.0.1       localhost"
    Write-OK 'Hosts file updated'
} else {
    Write-OK 'Hosts file localhost - OK'
}

# IE check
$ie = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Internet Explorer' `
    -Name svcVersion -ErrorAction SilentlyContinue
if (-not $ie) {
    $ie = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Internet Explorer' `
        -Name Version -ErrorAction SilentlyContinue
}
if ($ie) {
    $ieVer = if ($ie.svcVersion) { $ie.svcVersion } else { $ie.Version }
    if ([Version]$ieVer -lt [Version]$reqIE) {
        Write-Warn "Internet Explorer $ieVer (minimum $reqIE recommended)"
    } else {
        Write-OK "Internet Explorer $ieVer - OK"
    }
} else {
    Write-Warn 'Internet Explorer not detected. VIDA requires IE.'
}

# Port 80 (IIS)
$w3svc = Get-Service -Name W3SVC -ErrorAction SilentlyContinue
if ($w3svc -and $w3svc.Status -eq 'Running') {
    Write-Warn 'IIS (W3SVC) running on port 80. Stopping...'
    Stop-Service W3SVC -Force
    Set-Service W3SVC -StartupType Disabled
    Write-OK 'IIS stopped and disabled'
}

Write-OK 'Pre-flight checks passed'
