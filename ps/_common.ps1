# VIDA 2014D - Shared functions
# Requires PowerShell 3.0+

# Syntax-check all scripts (once per session, skipped on re-source)
if (-not $global:_VIDAParseChecked) {
    $private:parseErrors = @()
    foreach ($private:s in (Get-ChildItem "$PSScriptRoot\*.ps1" -Name)) {
        $private:errs = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $PSScriptRoot $private:s), [ref]$null, [ref]$private:errs) | Out-Null
        foreach ($private:e in $private:errs) {
            $private:parseErrors += "$($private:s):$($private:e.Extent.StartLineNumber): $($private:e.Message)"
        }
    }
    if ($private:parseErrors.Count -gt 0) {
        Write-Host ''
        Write-Host '  ERROR: Syntax errors found in scripts:' -ForegroundColor Red
        foreach ($private:msg in $private:parseErrors) {
            Write-Host "  ERROR: $private:msg" -ForegroundColor Red
        }
        Write-Host ''
        Write-Host 'Press any key to exit...' -ForegroundColor Yellow
        $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
        exit 1
    }
    $global:_VIDAParseChecked = $true
}

$ErrorActionPreference = 'Stop'

# TLS 1.2 required for Microsoft/Wayback downloads on Win7/8.1
[Net.ServicePointManager]::SecurityProtocol =
    [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Script:PSRoot      = $PSScriptRoot
$Script:ScriptRoot  = Split-Path -Parent $Script:PSRoot
$Script:DownloadsDir = Join-Path $Script:ScriptRoot 'downloads'
$Script:VIDAInstallDir = 'C:\VIDAInstall'
$Script:VIDAHome    = if ($env:VIDA_HOME) { $env:VIDA_HOME } else { 'C:\VIDA' }
$Script:Is64Bit     = [Environment]::Is64BitOperatingSystem
$Script:Checksums   = @{}
$Script:CompInfo    = @{}
$Script:VIDASettings = @{}

# --------------- Output helpers ---------------

function Write-Step([string]$Number, [string]$Text) {
    Write-Host ''
    Write-Host "[$Number] $Text" -ForegroundColor Cyan
    Write-Host ('-' * 60) -ForegroundColor DarkGray
}

function Write-Info([string]$Text) {
    Write-Host "  $Text"
}

function Write-OK([string]$Text) {
    Write-Host "  $Text" -ForegroundColor Green
}

function Write-Warn([string]$Text) {
    Write-Host "  WARNING: $Text" -ForegroundColor Yellow
}

function Write-Err([string]$Text) {
    Write-Host "  ERROR: $Text" -ForegroundColor Red
}

# --------------- Checksum ---------------

function Get-SHA256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','').ToLower()
        } finally { $stream.Close() }
    } finally { $sha.Dispose() }
}

function Test-Checksum([string]$Path, [string]$Expected) {
    if (-not $Expected) {
        Write-Warn "No checksum for $(Split-Path -Leaf $Path) - skipping verification"
        return $true
    }
    Write-Info 'Verifying checksum...'
    $actual = Get-SHA256 $Path
    if ($actual -ne $Expected.ToLower()) {
        Write-Err "Checksum mismatch for $(Split-Path -Leaf $Path)"
        Write-Err "  Expected: $Expected"
        Write-Err "  Got:      $actual"
        return $false
    }
    Write-OK 'Checksum OK'
    return $true
}

function Import-Checksums {
    $file = Join-Path $Script:DownloadsDir 'checksums.sha256'
    if (-not (Test-Path $file)) { return }
    foreach ($line in (Get-Content $file)) {
        if ($line -match '^([a-fA-F0-9]{64})\s+\*?(.+)$') {
            $Script:Checksums[$Matches[2].Trim()] = $Matches[1].ToLower()
        }
    }
}

function Get-KnownHash([string]$FileName) {
    if ($Script:Checksums.ContainsKey($FileName)) {
        return $Script:Checksums[$FileName]
    }
    return $null
}

# --------------- Download ---------------

function Invoke-FileDownload([string]$Url, [string]$OutFile, [string]$DisplayName) {
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.Timeout = 30000
    $resp = $req.GetResponse()
    $totalBytes = $resp.ContentLength
    $respStream = $resp.GetResponseStream()
    $fs = [IO.File]::Create($OutFile)
    try {
        $buffer = New-Object byte[] 65536
        $downloaded = 0
        $lastPct = -1
        while (($read = $respStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $fs.Write($buffer, 0, $read)
            $downloaded += $read
            if ($totalBytes -gt 0) {
                $pct = [math]::Floor($downloaded * 100 / $totalBytes)
                if ($pct -ne $lastPct) {
                    Write-Progress -Activity "Downloading $DisplayName" `
                        -Status "$([math]::Round($downloaded / 1MB, 1)) / $([math]::Round($totalBytes / 1MB, 1)) MB" `
                        -PercentComplete $pct
                    $lastPct = $pct
                }
            }
        }
    } finally {
        $fs.Close()
        $respStream.Close()
        $resp.Close()
    }
    Write-Progress -Activity "Downloading $DisplayName" -Completed
}

function Invoke-Download {
    param(
        [string]$FileName,
        [string]$Url,
        [string]$Url86,
        [string]$WaybackUrl,
        [string]$WaybackUrl86,
        [string]$FileName86,
        [string]$TargetDir = $Script:VIDAInstallDir,
        [string]$Hash
    )
    if (-not $Script:Is64Bit) {
        if ($FileName86) { $FileName = $FileName86 }
        if ($Url86) { $Url = $Url86 }
        if ($WaybackUrl86) { $WaybackUrl = $WaybackUrl86 }
    }
    if (-not $Hash) { $Hash = Get-KnownHash $FileName }
    $target = Join-Path $TargetDir $FileName

    if (Test-Path $target) {
        Write-Info "Found existing $target"
        if ($Hash -and -not (Test-Checksum $target $Hash)) {
            Write-Warn 'Existing file failed checksum - re-downloading'
            Remove-Item $target -Force
        } else {
            return $target
        }
    }

    $local = Join-Path $Script:DownloadsDir $FileName
    if (Test-Path $local) {
        Write-Info "Found pre-downloaded $FileName"
        if (-not $Hash -or (Test-Checksum $local $Hash)) {
            if (-not (Test-Path $TargetDir)) {
                New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
            }
            Copy-Item $local $target -Force
            Write-OK "Copied to $target"
            return $target
        }
        Write-Warn 'Pre-downloaded file failed checksum - will try downloading instead'
    }

    if (-not (Test-Path $TargetDir)) {
        New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
    }

    $ok = $false

    if ($Url) {
        Write-Info "Downloading $FileName..."
        try {
            Invoke-FileDownload $Url $target $FileName
            $ok = $true
            Write-OK 'Download complete.'
        } catch {
            Write-Warn "Primary download failed: $_"
            Remove-Item $target -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not $ok -and $WaybackUrl) {
        Write-Info 'Trying Wayback Machine...'
        try {
            Invoke-FileDownload $WaybackUrl $target $FileName
            $ok = $true
            Write-OK 'Download complete.'
        } catch {
            Write-Err "Wayback download also failed: $_"
            Remove-Item $target -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not $ok) {
        Write-Err "Failed to download $FileName"
        Write-Err "Download manually and place in: $TargetDir"
        return $null
    }

    if ($Hash -and -not (Test-Checksum $target $Hash)) {
        Remove-Item $target -Force
        return $null
    }
    return $target
}

# --------------- Service helpers ---------------

function Test-ServiceExists([string]$Name) {
    return $null -ne (Get-Service -Name $Name -ErrorAction SilentlyContinue)
}

function Wait-SqlReady {
    param(
        [string]$Instance = $Script:SqlLocalServer,
        [int]$Retries = 15
    )
    Write-Info 'Waiting for SQL Server to accept connections...'
    for ($i = 0; $i -lt $Retries; $i++) {
        try {
            $c = New-Object Data.SqlClient.SqlConnection "Server=$Instance;Integrated Security=true;Connection Timeout=5"
            $c.Open(); $c.Close()
            Write-OK 'SQL Server responding.'
            return $true
        } catch {
            Start-Sleep -Seconds 2
        }
    }
    Write-Warn 'SQL Server not responding yet.'
    return $false
}

# --------------- Process helpers ---------------

function Stop-VidaProcesses {
    $procs = @()
    $procs += Get-Process -Name 'VidaMonitor' -ErrorAction SilentlyContinue
    $vidaJdk = Join-Path $Script:VIDAHome 'jdk'
    foreach ($p in @('java','javaw')) {
        $procs += Get-Process -Name $p -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -and $_.Path.StartsWith($vidaJdk, [StringComparison]::OrdinalIgnoreCase) }
    }
    $procs = @($procs | Where-Object { $_ })
    if ($procs.Count -gt 0) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        $procs | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue
    }
}

# --------------- Admin helpers ---------------

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal $id
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    if (-not (Test-Admin)) {
        throw 'This script must be run as Administrator.'
    }
}

# --------------- WMI/CIM compatibility (Get-WmiObject removed in PS 7+) ---------------

$Script:_HasCimInstance = $null -ne (Get-Command Get-CimInstance -ErrorAction SilentlyContinue)

function Get-WmiInstance {
    param([string]$ClassName, [string]$Filter)
    $params = @{ ClassName = $ClassName }
    if ($Filter) { $params.Filter = $Filter }
    if ($Script:_HasCimInstance) {
        Get-CimInstance @params
    } else {
        if ($Filter) { Get-WmiObject $ClassName -Filter $Filter }
        else { Get-WmiObject $ClassName }
    }
}

# --------------- UI helpers ---------------

function Wait-ForKey([string]$Prompt = 'Press any key to continue...') {
    Write-Host ''
    Write-Host $Prompt -ForegroundColor Yellow
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
}

# --------------- DVD / install media ---------------

$Script:SetupRelPath   = 'Install\DVD\Vida_dvdheader\Main\setup.exe'
$Script:SettingsXmlRel = 'Install\DVD\Vida_dvdheader\Vida\alba\install\vida.install.settings.xml'
$Script:DVDDrive       = $null

function Find-VIDAMedia {
    if ($Script:DVDDrive) { return $Script:DVDDrive }
    foreach ($letter in [char[]]([int][char]'D'..[int][char]'Z')) {
        if (Test-Path "${letter}:\$($Script:SetupRelPath)") {
            $Script:DVDDrive = "${letter}:"
            return $Script:DVDDrive
        }
    }
    return $null
}

function Import-CompInfo {
    $dvd = Find-VIDAMedia
    if (-not $dvd) { return }
    $iniPath = "$dvd\Install\DVD\Vida_dvdheader\Compinfo.ini"
    if (-not (Test-Path $iniPath)) { return }

    $section = ''
    foreach ($line in (Get-Content $iniPath)) {
        $line = $line.Trim()
        if (-not $line -or $line.StartsWith(';')) { continue }
        if ($line -match '^\[(.+)\]$') {
            $section = $Matches[1]
        } elseif ($line -match '^([^=]+)=(.*)$') {
            $key = "$section.$($Matches[1].Trim())"
            $Script:CompInfo[$key] = $Matches[2].Trim()
        }
    }
}

function Get-CompInfoValue([string]$Key, $Default) {
    if ($Script:CompInfo.ContainsKey($Key)) { return $Script:CompInfo[$Key] }
    return $Default
}

# --------------- VIDA install settings (from XML on DVD) ---------------

function Import-VIDASettings {
    $dvd = Find-VIDAMedia
    if (-not $dvd) { return }
    $xmlPath = "$dvd\$($Script:SettingsXmlRel)"
    if (-not (Test-Path $xmlPath)) { return }
    try {
        [xml]$xml = Get-Content $xmlPath
        foreach ($prop in $xml.taskrunner.properties.property) {
            if ($prop.key -and $prop.value) {
                $Script:VIDASettings[$prop.key] = $prop.value
            }
        }
    } catch {
        Write-Warn "Could not parse VIDA settings XML: $_"
    }
}

function Get-VIDASettingValue([string]$Key, $Default) {
    if ($Script:VIDASettings.ContainsKey($Key)) { return $Script:VIDASettings[$Key] }
    return $Default
}

# --------------- Init ---------------

Import-Checksums
Import-CompInfo
Import-VIDASettings

# Derived SQL settings (media values override defaults)
$Script:SqlInstance    = Get-VIDASettingValue 'sqlserver.instance.name' (Get-CompInfoValue 'DBSection.Instance' 'Vida')
$Script:SqlUser        = Get-VIDASettingValue 'sqlserver.local.userid' (Get-CompInfoValue 'DBSection.User' 'sa')
$Script:SqlPassword    = Get-VIDASettingValue 'sqlserver.local.password' (Get-CompInfoValue 'DBSection.Pwd' 'GunnarS3g3')
$Script:SqlCollation   = Get-VIDASettingValue 'sqlserver.collation' 'SQL_Latin1_General_CP1_CI_AS'
$Script:SqlServiceName = "MSSQL`$$($Script:SqlInstance.ToUpper())"
$Script:SqlLocalServer = "(local)\$($Script:SqlInstance)"

