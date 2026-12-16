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

# --------------- PowerShell 2.0 engine ---------------

# SQL Server 2014 setup fails (exit 0x85940001) where Windows no longer knows the
# MicrosoftWindowsPowerShellV2 feature (Windows 11 24H2+, Server 2025). Microsoft's
# ps2DLC.zip puts the engine back: CLR 2.0 assemblies for the GAC plus registry values.
# HKLM\SOFTWARE\Microsoft\PowerShell\1 also holds the ShellIds PowerShell 5.1 uses, so
# only PowerShellEngine and the Install value are ever written or removed.
# powershell.exe -Version 2 cannot confirm the engine works: on those Windows versions it
# starts 5.1 instead, whatever is installed.
$Script:Ps2RegPath    = 'SOFTWARE\Microsoft\PowerShell\1'
$Script:Ps2PackageDir = Join-Path $Script:VIDAInstallDir 'ps2DLC'
$Script:Ps2Arch       = if ($Script:Is64Bit) { 'amd64' } else { 'x86' }

# Extracted package in $Script:Ps2PackageDir, downloading ps2DLC.zip if needed; $null if
# it is not available
function Get-Ps2Package {
    if (-not (Test-Path (Join-Path $Script:Ps2PackageDir 'Binaries'))) {
        $zip = Invoke-Download `
            -FileName 'ps2DLC.zip' `
            -Url 'https://download.microsoft.com/download/2b37839b-e146-465a-a78c-c9066609c553/ps2DLC.zip' `
            -WaybackUrl 'https://web.archive.org/web/2026/https://download.microsoft.com/download/2b37839b-e146-465a-a78c-c9066609c553/ps2DLC.zip'
        if (-not $zip) { return $null }
        # Extracted next to it and moved into place only when complete, so an interrupted
        # extraction is never taken for the package. The zip holds a ps2DLC folder.
        $tmp = "$($Script:Ps2PackageDir).extract"
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        Expand-Archive -LiteralPath $zip -DestinationPath $tmp
        if (Test-Path $Script:Ps2PackageDir) { Remove-Item $Script:Ps2PackageDir -Recurse -Force }
        Move-Item -LiteralPath (Join-Path $tmp (Split-Path -Leaf $Script:Ps2PackageDir)) -Destination $Script:Ps2PackageDir
        Remove-Item $tmp -Recurse -Force
    }
    return $Script:Ps2PackageDir
}

# Assemblies in the extracted package for the OS architecture, with the resources for
# $Locale, or for every language the package has if none is given
function Get-Ps2Assemblies([string]$Locale) {
    $resRoot = Join-Path $Script:Ps2PackageDir "ResourceBinaries\$($Script:Ps2Arch)"
    $dirs = @(Join-Path $Script:Ps2PackageDir "Binaries\$($Script:Ps2Arch)")
    if ($Locale) {
        $dirs += Join-Path $resRoot $Locale
    } else {
        $dirs += @(Get-ChildItem $resRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    }
    foreach ($dir in $dirs) {
        Get-ChildItem $dir -Filter '*.dll' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
    }
}

# The system locale if the package has resources for it (it ships 11 languages), en-US
# otherwise
function Resolve-Ps2Locale {
    $locale = (Get-WinSystemLocale).Name
    if (-not (Test-Path (Join-Path $Script:Ps2PackageDir "ResourceBinaries\$($Script:Ps2Arch)\$locale"))) {
        Write-Info "No PowerShell 2.0 language resources for system locale $locale - using en-US"
        $locale = 'en-US'
    }
    return $locale
}

# Directory the CLR 2.0 GAC (%SystemRoot%\assembly) keeps the assembly in $Path in;
# mixed-mode ones like pspluginwkr.dll go to GAC_64/GAC_32
function Get-Clr2GacPath([string]$Path) {
    $name = [Reflection.AssemblyName]::GetAssemblyName($Path)
    $gac = switch ($name.ProcessorArchitecture.ToString()) {
        'Amd64' { 'GAC_64' }
        'X86'   { 'GAC_32' }
        default { 'GAC_MSIL' }
    }
    $token = -join @($name.GetPublicKeyToken() | ForEach-Object { $_.ToString('x2') })
    return "$env:SystemRoot\assembly\$gac\$($name.Name)\$($name.Version)_$($name.CultureInfo.Name)_$token"
}

# GacInstall/GacRemove report failures to the event log instead of throwing
function New-GacPublisher {
    [void][Reflection.Assembly]::Load('System.EnterpriseServices, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b03f5f7f11d50a3a')
    return New-Object System.EnterpriseServices.Internal.Publish
}

# Values of the package's regkeyPowerShellEngine.reg. Its regkeyPowerShell.reg is left
# out: it would also set the machine-wide execution policy to Bypass.
function Get-Ps2EngineValues {
    $appBase = "$env:SystemRoot\System32\WindowsPowerShell\v1.0"
    return [ordered]@{
        ApplicationBase         = $appBase
        ConsoleHostAssemblyName = 'Microsoft.PowerShell.ConsoleHost, Version=1.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35, ProcessorArchitecture=msil'
        ConsoleHostModuleName   = "$appBase\Microsoft.PowerShell.ConsoleHost.dll"
        PowerShellVersion       = '2.0'
        PSCompatibleVersion     = '1.0, 2.0'
        RuntimeVersion          = 'v2.0.50727'
    }
}

function Test-Ps2EngineKey {
    $hklm = Open-LocalMachine
    try {
        $key = $hklm.OpenSubKey("$($Script:Ps2RegPath)\PowerShellEngine")
        if ($null -eq $key) { return $false }
        $key.Close()
        return $true
    } finally { $hklm.Close() }
}

# What is missing from the engine Add-Ps2Engine sets up for $Locale; nothing if complete
function Get-Ps2EngineIssues([string]$Locale) {
    $regPath = "HKLM\$($Script:Ps2RegPath)"
    $hklm = Open-LocalMachine
    try {
        $psKey = $hklm.OpenSubKey($Script:Ps2RegPath)
        $engineKey = $hklm.OpenSubKey("$($Script:Ps2RegPath)\PowerShellEngine")
        try {
            if ($null -eq $psKey -or $psKey.GetValue('Install') -ne 1) { "$regPath\Install" }
            $values = Get-Ps2EngineValues
            foreach ($name in $values.Keys) {
                if ($null -eq $engineKey -or $engineKey.GetValue($name) -ne $values[$name]) {
                    "$regPath\PowerShellEngine\$name"
                }
            }
        } finally {
            if ($null -ne $engineKey) { $engineKey.Close() }
            if ($null -ne $psKey) { $psKey.Close() }
        }
    } finally { $hklm.Close() }

    $assemblies = @(Get-Ps2Assemblies $Locale)
    if ($assemblies.Count -eq 0) { "assemblies in $($Script:Ps2PackageDir)" }
    foreach ($asm in $assemblies) {
        $gacPath = Get-Clr2GacPath $asm
        if (-not (Test-Path -LiteralPath $gacPath)) { $gacPath }
    }
}

function Add-Ps2Engine([string]$Locale) {
    $assemblies = @(Get-Ps2Assemblies $Locale)
    $publish = New-GacPublisher
    foreach ($asm in $assemblies) { $publish.GacInstall($asm) }
    Write-Info "$($assemblies.Count) PowerShell 2.0 assemblies installed into the GAC"

    $hklm = Open-LocalMachine
    try {
        $psKey = $hklm.CreateSubKey($Script:Ps2RegPath)
        try {
            # A repair finds the 1 written by the earlier run, so the original stays recorded
            $prevInstall = $psKey.GetValue('Install')
            if ($null -eq $prevInstall) {
                Set-InstallerState -Name 'AddedPowerShell2Install' -Value 1 -Kind DWord
            } elseif ($prevInstall -ne 1) {
                Set-InstallerState -Name 'PrevPowerShell2Install' -Value $prevInstall -Kind $psKey.GetValueKind('Install')
            }
            if ($prevInstall -ne 1) {
                $psKey.SetValue('Install', 1, [Microsoft.Win32.RegistryValueKind]::DWord)
            }
            $engineKey = $psKey.CreateSubKey('PowerShellEngine')
            try {
                $values = Get-Ps2EngineValues
                foreach ($name in $values.Keys) { $engineKey.SetValue($name, $values[$name]) }
            } finally { $engineKey.Close() }
        } finally { $psKey.Close() }
    } finally { $hklm.Close() }
    Write-Info "Registered the engine in HKLM\$($Script:Ps2RegPath)\PowerShellEngine"
}

# Makes sure SQL Server 2014 setup finds the PowerShell 2.0 engine: re-checks an engine
# this installer added and repairs it if an earlier run left it incomplete, and adds it
# where Windows no longer has the feature. Throws if it cannot be added.
function Install-Ps2Engine {
    $state = Get-InstallerState
    if ($state.ContainsKey('AddedPowerShell2')) {
        if (-not (Get-Ps2Package)) {
            if (Test-Ps2EngineKey) {
                Write-Warn 'PowerShell 2.0 package not available - could not check the PowerShell 2.0 engine'
                return
            }
            throw 'PowerShell 2.0 package download failed. See errors above.'
        }
        # Without a recorded locale it is not known which resources an earlier run
        # installed, so none is recorded now and uninstall removes those of every language
        $locale = if ($state.ContainsKey('Ps2Locale')) { $state['Ps2Locale'] } else { Resolve-Ps2Locale }
        $issues = @(Get-Ps2EngineIssues $locale)
        if ($issues.Count -eq 0) {
            Write-OK 'PowerShell 2.0 engine - OK'
            return
        }
        Write-Warn "PowerShell 2.0 engine from an earlier run is incomplete, missing: $($issues -join ', ')"
        Write-Info 'Adding the PowerShell 2.0 engine again, because SQL Server 2014 setup requires it.'
    } elseif (Test-Ps2EngineKey) {
        Write-OK 'PowerShell 2.0 engine - OK'
        return
    } elseif (-not (Get-Command Get-WindowsOptionalFeature -ErrorAction SilentlyContinue)) {
        # Windows 7: the engine is part of the OS, so its registration should be there
        Write-Warn "PowerShell 2.0 engine not registered (HKLM\$($Script:Ps2RegPath)\PowerShellEngine missing) - SQL Server 2014 setup may fail"
        return
    } else {
        $feature = $null
        try {
            $feature = Get-WindowsOptionalFeature -Online -FeatureName MicrosoftWindowsPowerShellV2
        } catch {
            # 0x800F080C: feature name unknown, the expected answer where it was removed
            if ($_.Exception.HResult -ne 0x800F080C) {
                Write-Warn "Could not query the MicrosoftWindowsPowerShellV2 feature: $($_.Exception.Message)"
                Write-Warn 'Not adding PowerShell 2.0; SQL Server setup reports it if it is missing.'
                return
            }
        }
        if ($feature) {
            # A disabled feature is fine, SQL Server setup only fails when it is unknown
            Write-OK "PowerShell 2.0 feature present ($($feature.State)) - OK"
            return
        }
        Write-Info 'This Windows version no longer includes PowerShell 2.0.'
        Write-Info 'Adding the PowerShell 2.0 engine back, because SQL Server 2014 setup requires it.'
        if (-not (Get-Ps2Package)) {
            throw 'PowerShell 2.0 package download failed. See errors above.'
        }
        # Mostly the selection of the package's own loadGAC.ps1: engine for the OS
        # architecture, resources for the system locale, but en-US where the package has
        # none for it rather than none at all
        $locale = Resolve-Ps2Locale
        Set-InstallerState -Name 'AddedPowerShell2' -Value 1 -Kind DWord
        Set-InstallerState -Name 'Ps2Locale' -Value $locale -Kind String
    }

    Add-Ps2Engine $locale
    $issues = @(Get-Ps2EngineIssues $locale)
    if ($issues.Count -gt 0) {
        throw "PowerShell 2.0 engine still incomplete after adding it, missing: $($issues -join ', ')"
    }
    Write-OK 'PowerShell 2.0 engine added'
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

# VIDA setup's language pass (alba.exe) connects through the legacy 32-bit ODBC driver
# {SQL Server}, which can time out on (local)\VIDA (seen on Windows 11 build 26300) for
# reasons not known. Client aliases to the instance's local named pipe fix it. SQL
# Server listens on that pipe even with the Named Pipes protocol disabled, so they are
# set on every Windows version. The 32-bit driver reads the 32-bit registry view on x64.
$Script:SqlAliasKeyPath = 'SOFTWARE\Microsoft\MSSQLServer\Client\ConnectTo'
$Script:SqlAliasViews   = @([Microsoft.Win32.RegistryView]::Registry64)
if ($Script:Is64Bit) { $Script:SqlAliasViews += [Microsoft.Win32.RegistryView]::Registry32 }

function Get-SqlClientAliases {
    $inst = $Script:SqlInstance.ToUpper()
    $target = "DBNMPNTW,\\.\pipe\MSSQL`$$inst\sql\query"
    return [ordered]@{ "(local)\$inst" = $target; ".\$inst" = $target }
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
# HKLM key recording what Enable-SqlSmoDevPath and Install-Ps2Engine changed, so
# uninstall reverts only that; each removes only its own values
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

function Get-InstallerState {
    $state = @{}
    $hklm = Open-LocalMachine
    try {
        $key = $hklm.OpenSubKey($Script:StateKeyPath)
        if ($null -ne $key) {
            try {
                foreach ($name in $key.GetValueNames()) { $state[$name] = $key.GetValue($name) }
            } finally { $key.Close() }
        }
    } finally { $hklm.Close() }
    return $state
}

# Deletes the values from the state key, and the key once nothing else is left in it
function Remove-InstallerState([string[]]$Names) {
    $hklm = Open-LocalMachine
    try {
        $key = $hklm.OpenSubKey($Script:StateKeyPath, $true)
        if ($null -eq $key) { return }
        try {
            foreach ($name in $Names) { $key.DeleteValue($name, $false) }
            $empty = $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0
        } finally { $key.Close() }
        if ($empty) { $hklm.DeleteSubKey($Script:StateKeyPath, $false) }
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
    Remove-InstallerState @('AddedRuntime', 'AddedDevelopmentMode', 'PrevDeveloperInstallation', 'PreviousDevPath')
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

