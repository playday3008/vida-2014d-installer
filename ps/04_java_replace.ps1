. "$PSScriptRoot\_common.ps1"

Write-Step '4/6' 'Java JDK 7u80 replacement (KB3163018 fix)'

$vidaJdk = Join-Path $Script:VIDAHome 'jdk'
# Same path on both architectures: x64 JDK → Program Files, true x86 has no Program Files (x86)
$jdkInstallDir = 'C:\Program Files\Java\jdk1.7.0_80'

function Test-Jdk7u80([string]$JdkDir) {
    $java = Join-Path $JdkDir 'bin\java.exe'
    if (-not (Test-Path $java)) { return $false }
    # java -version writes to stderr; capture without triggering $ErrorActionPreference
    try { $javaVer = & $java -version 2>&1 | Select-Object -First 1 }
    catch { $javaVer = "$_" }
    return "$javaVer" -match '1\.7\.0_80'
}

# Check if already done
if (Test-Jdk7u80 $vidaJdk) {
    Write-OK 'JDK 7u80 already in place'
    return
}

Stop-VidaProcesses

# A re-run of VIDA setup puts its bundled JDK back, and installing over an existing
# JDK 7u80 fails in MSI repair mode (1603)
if (Test-Jdk7u80 $jdkInstallDir) {
    Write-Info "Reusing the JDK 7u80 installed in $jdkInstallDir"
} else {
    $jdkExe = Invoke-Download `
        -FileName 'jdk-7u80-windows-x64.exe' `
        -FileName86 'jdk-7u80-windows-i586.exe' `
        -Url 'https://repo.huaweicloud.com/java/jdk/7u80-b15/jdk-7u80-windows-x64.exe' `
        -Url86 'https://repo.huaweicloud.com/java/jdk/7u80-b15/jdk-7u80-windows-i586.exe' `
        -WaybackUrl 'https://web.archive.org/web/2025/https://repo.huaweicloud.com/java/jdk/7u80-b15/jdk-7u80-windows-x64.exe' `
        -WaybackUrl86 'https://web.archive.org/web/2025/https://repo.huaweicloud.com/java/jdk/7u80-b15/jdk-7u80-windows-i586.exe'

    if (-not $jdkExe) {
        throw 'JDK 7u80 download failed. See errors above.'
    }

    # Install JDK silently
    Write-Info 'Installing JDK 7u80 (silent)...'
    $proc = Start-Process -FilePath $jdkExe -ArgumentList '/s' -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        throw "JDK installation failed with exit code $($proc.ExitCode)"
    }

    if (-not (Test-Path $jdkInstallDir)) {
        throw "JDK directory not found at $jdkInstallDir after installation."
    }
}

# Replace VIDA's bundled JDK with a symlink to the installed one
if (Test-Path $vidaJdk) {
    $item = Get-Item $vidaJdk -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $item.Delete()
    } else {
        Remove-Item $vidaJdk -Recurse -Force
    }
}

Write-Info 'Creating symlink to JDK 7u80...'
cmd /c mklink /J "$vidaJdk" "$jdkInstallDir" | Out-Null

if (Test-Path "$vidaJdk\bin\java.exe") {
    Write-OK 'JDK 7u80 linked into VIDA'
} else {
    Write-Warn 'Symlink failed, copying JDK files instead...'
    Copy-Item $jdkInstallDir $vidaJdk -Recurse -Force
    if (-not (Test-Path "$vidaJdk\bin\java.exe")) {
        throw 'Failed to copy JDK into VIDA directory.'
    }
    Write-Info 'Removing standalone JDK installation...'
    $jdkUninstall = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -EA SilentlyContinue |
        Get-ItemProperty -EA SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Java SE Development Kit 7 Update 80*' } |
        Select-Object -First 1
    if ($jdkUninstall) {
        Start-Process msiexec -ArgumentList "/x `"$($jdkUninstall.PSChildName)`" /qn" -Wait
    } else {
        Remove-Item $jdkInstallDir -Recurse -Force -EA SilentlyContinue
    }
    Write-OK 'JDK 7u80 copied into VIDA'
}
