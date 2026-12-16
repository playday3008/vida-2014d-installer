# VIDA 2014D - Shared functions
# Requires PowerShell 5.0+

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

# SQL Server 2014 SP3 Express package for the OS architecture, $null if unavailable.
# Install runs it to install the VIDA instance, uninstall to remove it when Setup
# Bootstrap is gone.
function Get-SqlExpressPackage {
    return Invoke-Download `
        -FileName 'SQLEXPR2014SP3_x64_ENU.exe' `
        -FileName86 'SQLEXPR2014SP3_x86_ENU.exe' `
        -Url 'https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x64_ENU.exe' `
        -Url86 'https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x86_ENU.exe' `
        -WaybackUrl 'https://web.archive.org/web/2025/https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x64_ENU.exe' `
        -WaybackUrl86 'https://web.archive.org/web/2025/https://download.microsoft.com/download/3/9/f/39f968fa-debb-4960-8f9e-0e7bb3035959/SQLEXPR_x86_ENU.exe'
}

# Runs the package from Get-SqlExpressPackage with setup arguments and returns the
# process. It extracts itself into the working directory as <package name>\ and leaves
# that behind, so it runs in $Script:VIDAInstallDir and the folder is removed afterwards.
function Invoke-SqlExpressPackage([string]$Path, [string]$Arguments) {
    $proc = $null
    try {
        # -Wait rather than WaitForExit(): it also waits for the setup.exe the package
        # starts from the extracted folder
        $proc = Start-Process -FilePath $Path -ArgumentList $Arguments -WorkingDirectory $Script:VIDAInstallDir -Wait -PassThru
        return $proc
    } finally {
        $extracted = Join-Path $Script:VIDAInstallDir ([IO.Path]::GetFileNameWithoutExtension($Path))
        if (Test-Path -LiteralPath $extracted) {
            # No process object: Start-Process threw or the wait was interrupted (Ctrl+C),
            # and setup may still be running from the folder
            if ($proc -and $proc.HasExited) {
                Remove-Item -LiteralPath $extracted -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $extracted) {
                    Write-Warn "Could not remove the extracted SQL Server Express package: $extracted"
                }
            } else {
                Write-Warn "Left the extracted SQL Server Express package in place, SQL Server setup may still be running from it: $extracted"
            }
        }
    }
}

# --------------- Service helpers ---------------

function Test-ServiceExists([string]$Name) {
    return $null -ne (Get-Service -Name $Name -ErrorAction SilentlyContinue)
}

function Get-ServiceExePath([string]$Name) {
    $svc = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -Name ImagePath -ErrorAction SilentlyContinue
    if (-not $svc) { return $null }
    $img = [Environment]::ExpandEnvironmentVariables($svc.ImagePath)
    # ImagePath is '"C:\path\app.exe" -args', or unquoted for some services
    if ($img -match '^"?([^"]+?\.exe)') { return $Matches[1] }
    return $null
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

# Returns $true if the AccessServer database is attached, $false if SQL Server
# answered and it is not, $null if SQL Server could not be queried (down, login failed)
function Test-VIDADatabase {
    $connStr = "Server=$($Script:SqlLocalServer);User Id=$($Script:SqlUser);Password=$($Script:SqlPassword);Connection Timeout=15"
    $conn = New-Object Data.SqlClient.SqlConnection $connStr
    $cmd = $null
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = "SELECT DB_ID('AccessServer')"
        return -not ($cmd.ExecuteScalar() -is [DBNull])
    } catch {
        Write-Warn "Could not query SQL Server $($Script:SqlLocalServer): $($_.Exception.Message)"
        return $null
    } finally {
        if ($null -ne $cmd) { $cmd.Dispose() }
        $conn.Dispose()
    }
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
    # VidaMonitor starts JBoss in a hidden console that waits on 'pause' after JBoss
    # stops, so these never exit on their own
    $cmds = try { Get-WmiInstance -ClassName Win32_Process -Filter "Name='cmd.exe'" } catch { @() }
    $procs += $cmds |
        Where-Object { $_.CommandLine -match '\bjboss\.bat\b' } |
        ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue }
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

# --------------- SMO assembly override (DEVPATH) ---------------

# alba.exe (VIDA setup) runs on the 32-bit CLR 2.0 and binds Microsoft.SqlServer.*
# 10.0.0.0, but SQL Server 2014 only ships 12.0.0.0. With developmentMode enabled in
# the CLR 2.0 machine.config, the runtime loads assemblies from DEVPATH by file name
# without checking the version.
# developmentMode without DEVPATH stops every CLR 2.0 program, so both stay set for
# good: they are never split, and re-running repairs them. VIDA Configuration's SMO
# 10.0-referencing Framework.SqlServer.dll does not need them: all its tabs opened and
# changes saved without DEVPATH on Windows 7 and 11.
# CLR 2.0 reads DEVPATH as a single directory (';'-separated lists only worked up to
# 1.1), so VIDA needs the variable to itself.
$Script:DevPathDir        = Join-Path $Script:VIDAInstallDir 'assemblies'
$Script:Clr2MachineConfig = "$env:SystemRoot\Microsoft.NET\Framework\v2.0.50727\Config\machine.config"
$Script:EnvKeyPath        = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
# HKLM key recording what Enable-SqlSmoDevPath changed, so uninstall reverts only that
$Script:StateKeyPath      = 'SOFTWARE\VIDA 2014D Installer'

function Test-VIDADevPath([string]$Value) {
    return $Value -and $Value.TrimEnd('\', ';') -eq $Script:DevPathDir
}

# The 64-bit registry view even from a 32-bit process; on 32-bit Windows the only one
function Open-LocalMachine([Microsoft.Win32.RegistryView]$View = [Microsoft.Win32.RegistryView]::Registry64) {
    return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $View)
}

function Set-InstallerState([string]$Name, $Value, [Microsoft.Win32.RegistryValueKind]$Kind) {
    $hklm = Open-LocalMachine
    try {
        $key = $hklm.CreateSubKey($Script:StateKeyPath)
        try { $key.SetValue($Name, $Value, $Kind) } finally { $key.Close() }
    } finally { $hklm.Close() }
}

function Get-XmlDocument([string]$Path) {
    $doc = New-Object Xml.XmlDocument
    $doc.PreserveWhitespace = $true
    $doc.Load($Path)
    # Unary comma: return the document itself, never its enumerated child nodes
    return ,$doc
}

function Save-XmlAtomic([Xml.XmlDocument]$Doc, [string]$Path) {
    $tmp = "$Path.tmp"
    $Doc.Save($tmp)
    # [NullString] because PowerShell would pass $null to a string parameter as ''
    [IO.File]::Replace($tmp, $Path, [NullString]::Value)
}

# Inserts before the parent's closing-tag whitespace and reuses the indentation of
# its first child, so the file stays readable. Remove-XmlChild undoes exactly this.
function Add-XmlChild([Xml.XmlNode]$Parent, [Xml.XmlNode]$Child) {
    $tail = $Parent.LastChild
    if ($null -ne $tail -and $tail.NodeType -eq [Xml.XmlNodeType]::Whitespace) {
        [void]$Parent.InsertBefore($Child, $tail)
        $first = $Parent.FirstChild
        if (-not [object]::ReferenceEquals($first, $Child) -and $first.NodeType -eq [Xml.XmlNodeType]::Whitespace) {
            [void]$Parent.InsertBefore($Parent.OwnerDocument.CreateWhitespace($first.Value), $Child)
        }
    } else {
        [void]$Parent.AppendChild($Child)
    }
}

function Remove-XmlChild([Xml.XmlNode]$Node) {
    $parent = $Node.ParentNode
    $prev = $Node.PreviousSibling
    if ($null -ne $prev -and $prev.NodeType -eq [Xml.XmlNodeType]::Whitespace) {
        [void]$parent.RemoveChild($prev)
    }
    [void]$parent.RemoveChild($Node)
}

# Serialized form for comparing documents; <a/> and <a></a> compare equal
function Get-NormalizedXml([Xml.XmlDocument]$Doc) {
    $copy = $Doc.CloneNode($true)
    foreach ($e in $copy.SelectNodes('//*[not(node())]')) { $e.IsEmpty = $true }
    return $copy.OuterXml
}

# Points the machine DEVPATH (and this process's, for the programs it starts) at
# $Script:DevPathDir, recording a different previous value for uninstall
function Set-VIDADevPath {
    if (-not (Test-Path $Script:DevPathDir)) {
        New-Item -ItemType Directory -Path $Script:DevPathDir -Force | Out-Null
    }
    # Read raw so a REG_EXPAND_SZ value can be saved and restored unexpanded
    $envKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Script:EnvKeyPath)
    try {
        $current = $envKey.GetValue('DEVPATH', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $currentKind = if ($null -ne $current) { $envKey.GetValueKind('DEVPATH') } else { $null }
    } finally { $envKey.Close() }
    if (-not (Test-VIDADevPath $current)) {
        if ($current) {
            Write-Host ''
            Write-Warn "Machine DEVPATH is already set to: $current"
            Write-Warn "VIDA needs DEVPATH to itself (CLR 2.0 reads a single directory), so it is replaced."
            Write-Warn 'Whatever relied on the old value stops finding its assemblies; uninstall.cmd restores it.'
            Write-Host ''
            Set-InstallerState -Name 'PreviousDevPath' -Value $current -Kind $currentKind
        }
        [Environment]::SetEnvironmentVariable('DEVPATH', $Script:DevPathDir, 'Machine')
        Write-OK "DEVPATH set machine-wide: $($Script:DevPathDir)"
    }
    $env:DEVPATH = $Script:DevPathDir
}

function Enable-SqlSmoDevPath {
    if (-not (Test-Path $Script:DevPathDir)) {
        New-Item -ItemType Directory -Path $Script:DevPathDir -Force | Out-Null
    }

    $linked = 0
    foreach ($gacType in @('GAC_MSIL', 'GAC_32')) {
        $gacDir = Join-Path "$env:SystemRoot\assembly" $gacType
        if (-not (Test-Path $gacDir)) { continue }
        foreach ($asmDir in (Get-ChildItem $gacDir -Directory -Filter 'Microsoft.SqlServer.*' -ErrorAction SilentlyContinue)) {
            $verDir = Get-ChildItem $asmDir.FullName -Directory -Filter '12.0.0.0__*' -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $verDir) { continue }
            $dll = Join-Path $verDir.FullName ($asmDir.Name + '.dll')
            if (-not (Test-Path $dll)) { continue }
            $link = Join-Path $Script:DevPathDir ($asmDir.Name + '.dll')
            # Always recreate: existence checks on a dangling link are unreliable, and
            # File.Delete removes the link itself (no-op if absent)
            [IO.File]::Delete($link)
            New-Item -ItemType SymbolicLink -Path $link -Target $dll -Force | Out-Null
            $linked++
        }
    }
    Write-Info "$linked SQL Server 12.0 assemblies linked into $($Script:DevPathDir)"

    # Drop links whose target is gone and count the usable ones. The target is read
    # from the link itself and checked directly, which works for dangling links.
    $usable = 0
    foreach ($f in @(Get-ChildItem $Script:DevPathDir -Filter '*.dll' -Force -ErrorAction SilentlyContinue)) {
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $target = "$(@($f.Target)[0])" -replace '^\\\?\?\\', ''
            if ($target -and -not (Test-Path -LiteralPath $target)) {
                [IO.File]::Delete($f.FullName)
                Write-Info "Removed dangling link $($f.Name)"
                continue
            }
        }
        $usable++
    }
    $mcPath = $Script:Clr2MachineConfig
    $mc = $null
    $dm = $null
    if (Test-Path $mcPath) {
        $mc = Get-XmlDocument $mcPath
        $dm = $mc.SelectSingleNode('/configuration/runtime/developmentMode')
    }
    $dmEnabled = $null -ne $dm -and $dm.GetAttribute('developerInstallation') -eq 'true'

    $skipReason = $null
    if ($usable -eq 0) {
        $skipReason = "No SQL Server 12.0 assemblies available in $($Script:DevPathDir)"
    } elseif ($null -eq $mc) {
        $skipReason = "CLR 2.0 machine.config not found ($mcPath)"
    }
    if ($skipReason) {
        # A developmentMode left without DEVPATH (by older versions of this installer)
        # stops every CLR 2.0 program; DEVPATH alone changes nothing, even pointing at a
        # directory without the assemblies
        if ($dmEnabled -and -not [Environment]::GetEnvironmentVariable('DEVPATH', 'Machine')) {
            Write-Warn "$skipReason - assembly override not enabled, but DEVPATH is set anyway: developmentMode is already enabled in machine.config, and without DEVPATH no .NET 2.0 program starts"
            Set-VIDADevPath
        } else {
            Write-Warn "$skipReason - DEVPATH not enabled"
        }
        return
    }

    # DEVPATH first: on its own it changes nothing, while developmentMode without it
    # stops every CLR 2.0 program, so an interruption never leaves only developmentMode
    Set-VIDADevPath

    if (-not $dmEnabled) {
        $backup = "$mcPath.vida-backup"
        if (-not (Test-Path $backup)) {
            Copy-Item $mcPath $backup
            Write-Info "machine.config backed up to $backup"
        }
        if ($null -eq $dm) {
            $rt = $mc.SelectSingleNode('/configuration/runtime')
            if ($null -eq $rt) {
                Set-InstallerState -Name 'AddedRuntime' -Value 1 -Kind DWord
                $rt = $mc.CreateElement('runtime')
                Add-XmlChild $mc.DocumentElement $rt
            }
            Set-InstallerState -Name 'AddedDevelopmentMode' -Value 1 -Kind DWord
            $dm = $mc.CreateElement('developmentMode')
            Add-XmlChild $rt $dm
        } else {
            Set-InstallerState -Name 'PrevDeveloperInstallation' -Value $dm.GetAttribute('developerInstallation') -Kind String
        }
        $dm.SetAttribute('developerInstallation', 'true')
        Save-XmlAtomic $mc $mcPath
        Write-OK 'developmentMode enabled in CLR 2.0 machine.config'
    }

    $userDevPath = [Environment]::GetEnvironmentVariable('DEVPATH', 'User')
    if ($userDevPath -and -not (Test-VIDADevPath $userDevPath)) {
        Write-Warn "User DEVPATH ($userDevPath) overrides the machine value for $env:USERNAME at logon"
    }
    Write-OK 'SQL Server assembly override (DEVPATH) active'
}

# Reverts only what Enable-SqlSmoDevPath recorded in the state key, and removes a
# developmentMode that would otherwise be left without a machine DEVPATH
function Disable-SqlSmoDevPath {
    $noExpand = [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
    $saved = @{}
    $prevKind = $null
    $hklm = Open-LocalMachine
    try {
        $stateKey = $hklm.OpenSubKey($Script:StateKeyPath)
        if ($null -ne $stateKey) {
            try {
                foreach ($name in $stateKey.GetValueNames()) { $saved[$name] = $stateKey.GetValue($name, $null, $noExpand) }
                if ($saved.ContainsKey('PreviousDevPath')) { $prevKind = $stateKey.GetValueKind('PreviousDevPath') }
            } finally { $stateKey.Close() }
        }
    } finally { $hklm.Close() }

    $envKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Script:EnvKeyPath)
    try { $current = $envKey.GetValue('DEVPATH', $null, $noExpand) } finally { $envKey.Close() }
    $ownDevPath = Test-VIDADevPath $current
    # What the machine DEVPATH will be once this has run
    $devPathAfter = if ($ownDevPath) { $saved['PreviousDevPath'] } else { $current }

    # machine.config first, DEVPATH after it: a failure in between must not leave
    # developmentMode without DEVPATH
    $mcPath = $Script:Clr2MachineConfig
    $backup = "$mcPath.vida-backup"
    if (Test-Path $mcPath) {
        $mc = Get-XmlDocument $mcPath
        $changed = $false
        $orphaned = $false
        $dm = $mc.SelectSingleNode('/configuration/runtime/developmentMode')
        if ($null -ne $dm) {
            if ($saved.ContainsKey('AddedDevelopmentMode')) {
                Remove-XmlChild $dm
                $changed = $true
            } elseif ($saved.ContainsKey('PrevDeveloperInstallation')) {
                if ($saved['PrevDeveloperInstallation']) {
                    $dm.SetAttribute('developerInstallation', $saved['PrevDeveloperInstallation'])
                } else {
                    $dm.RemoveAttribute('developerInstallation')
                }
                $changed = $true
            } elseif ($dm.GetAttribute('developerInstallation') -eq 'true' -and -not $devPathAfter) {
                # A user DEVPATH does not count: it only helps that one user, while every
                # other account and service could no longer start a .NET 2.0 program
                Remove-XmlChild $dm
                $changed = $true
                $orphaned = $true
            }
        }
        $rt = $mc.SelectSingleNode('/configuration/runtime')
        if ($saved.ContainsKey('AddedRuntime') -and $null -ne $rt -and $null -eq $rt.SelectSingleNode('*')) {
            Remove-XmlChild $rt
            $changed = $true
        }
        if ($changed) {
            # Put the original bytes back if nothing else changed since the backup
            if ((Test-Path $backup) -and (Get-NormalizedXml (Get-XmlDocument $backup)) -eq (Get-NormalizedXml $mc)) {
                Copy-Item $backup "$mcPath.tmp" -Force
                [IO.File]::Replace("$mcPath.tmp", $mcPath, [NullString]::Value)
            } else {
                Save-XmlAtomic $mc $mcPath
            }
            if ($orphaned) {
                Write-Info 'Removed developmentMode left without DEVPATH (it stops every .NET 2.0 program from starting)'
            } else {
                Write-Info 'Reverted developmentMode in CLR 2.0 machine.config'
            }
        }
    }

    # Written straight to the registry to keep the original value kind; no broadcast,
    # so it takes effect after the reboot uninstall offers
    if ($ownDevPath) {
        $envKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Script:EnvKeyPath, $true)
        try {
            if ($saved.ContainsKey('PreviousDevPath')) {
                $envKey.SetValue('DEVPATH', $saved['PreviousDevPath'], $prevKind)
                Write-Info "Restored previous DEVPATH: $($saved['PreviousDevPath'])"
            } else {
                $envKey.DeleteValue('DEVPATH', $false)
                Write-Info 'Removed: DEVPATH'
            }
        } finally { $envKey.Close() }
    } elseif ($current) {
        Write-Info "DEVPATH ($current) was not set by this installer - leaving it"
    }

    if ($null -eq $stateKey) { return }
    if (Test-Path $backup) {
        Remove-Item $backup -Force
        Write-Info "Removed: $backup"
    }
    $hklm = Open-LocalMachine
    try { $hklm.DeleteSubKeyTree($Script:StateKeyPath, $false) } finally { $hklm.Close() }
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

