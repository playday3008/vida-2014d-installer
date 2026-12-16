# VIDA 2014D Installer

Automated installer for VIDA 2014D (Volvo diagnostic software), targeting Windows 7 SP1 Pro, Windows 8.1, Windows 10 and Windows 11, primarily for QEMU/KVM VMs. PowerShell 5.0+ with batch file entry points. Covers SQL Server Express, JDK replacement, patching, and post-install configuration. Idempotent — can be re-run safely after failures.

## Disclaimer

This project is not affiliated with, endorsed by, or associated with Volvo, Ford, or any of their subsidiaries. VIDA is proprietary software owned by Volvo Car Corporation. This software is provided as-is with no warranty — use at your own risk.

## Prerequisites

- **OS:** Windows 7 SP1 Pro, Windows 8.1, Windows 10 or Windows 11 (x86 or x64). Windows 8 (not 8.1) is not supported: WMF 5.1 is not available for it.
- **PowerShell:** 5.0+ (Windows 7 SP1 and 8.1 users: install [WMF 5.1](https://www.microsoft.com/en-us/download/details.aspx?id=54616); on Windows 7 it needs .NET Framework 4.5.2 or later first)
- **Admin rights** required
- **VIDA 2014D ISO** — download from [svdns.info](https://svdns.info/links-downloads/)
  - SHA256: `200a0f8e4faca30c6c0e2aa7035be176c12ad3111658db777015e9fe2044c59f`
  - Mount or burn to a drive; the installer scans drives D–Z for VIDA media automatically

## Recommended VM Setup

This installer is designed primarily for virtual machines.

| Resource | Recommended |
|----------|-------------|
| CPU      | 2–4 cores   |
| RAM      | 4–6 GB      |
| Disk     | 60 GB       |

Works with QEMU/KVM, VirtualBox, or VMware. Mount the VIDA ISO as a CD/DVD drive in the VM.

## Quick Start

```
install.cmd        # Full install (SQL Server, VIDA, JDK, patch, post-install)
patch.cmd          # Re-apply patch only
uninstall.cmd      # Full teardown (apps, SQL, registry, firewall, env vars)
```

All three auto-elevate to admin. The installer is idempotent — completed steps are skipped on re-run. A reboot is required after installation.

After the reboot, start VIDA Monitor from its desktop shortcut, wait for the green play icon in the system tray, then open VIDA with the `VIDA` shortcut on the desktop or in the Start Menu. It opens VIDA in Internet Explorer on every Windows version; double-clicking the tray icon only works where Internet Explorer 11 still starts on its own (e.g. Windows 7/8.1).

## Installation Steps

| Step | Script               | What it does                                              |
|------|----------------------|-----------------------------------------------------------|
| 1    | `01_preflight.ps1`   | Validates OS, RAM, .NET, PS 2.0, disk, IE, hosts file     |
| 2    | `02_sql_express.ps1` | Installs SQL Server 2014 SP3 Express (skipped if present) |
| 3    | `03_vida_setup.ps1`  | Launches VIDA DVD installer (interactive)                 |
| 4    | `04_java_replace.ps1`| Replaces bundled JDK with 7u80                            |
| 5    | `05_vida_patch.ps1`  | Applies patch (license + class files)                     |
| 6    | `06_post_install.ps1`| DEVPATH override, firewall, registry, shortcuts           |

## Machine-wide changes (DEVPATH)

VIDA setup (`alba.exe`, through `alba.core.tasks.dll`) is a 32-bit .NET 2.0 program built against the SQL Server 2008 management assemblies (SMO, `Microsoft.SqlServer.*` 10.0.0.0), but SQL Server 2014 only installs 12.0.0.0. VIDA Configuration also loads `Framework.SqlServer.dll`, which references SMO 10.0, but going through all its tabs and saving changes worked without `DEVPATH` on Windows 7 and Windows 11. To bridge the version gap, the installer makes two permanent machine-wide changes:

- The `DEVPATH` system environment variable is set to `C:\VIDAInstall\assemblies`.
- `<developmentMode developerInstallation="true"/>` is added to the 32-bit .NET 2.0 `machine.config` in `%SystemRoot%\Microsoft.NET\Framework\v2.0.50727\Config`. The original file is backed up once as `machine.config.vida-backup` next to it.

Together they make the .NET 2.0 runtime load assemblies found in `DEVPATH` by file name, without checking their version. Side effects:

- This applies to every 32-bit .NET 2.0-3.5 application on the machine, not only VIDA. Other 32-bit tools built against SQL Server 2005-2012 SMO load the SQL Server 2014 assemblies from `C:\VIDAInstall\assemblies` instead of their own.
- The .NET 2.0 runtime reads `DEVPATH` as a single directory, so VIDA needs it to itself. If `DEVPATH` was already set, the installer replaces it with a warning and records the old value; `uninstall.cmd` restores it.
- A user-level `DEVPATH` overrides the system one for that user. The installer warns if the installing user has one.

`developmentMode` and `DEVPATH` have to stay together: with `developmentMode` set and no `DEVPATH`, no .NET 2.0 program on the machine starts (VIDA Monitor and VIDA Configuration close right away, PowerShell 2.0 reports that starting the CLR failed). Older versions of this installer enabled both only while VIDA setup ran and left `developmentMode` behind without `DEVPATH` when step 3 was interrupted, which is what broke VIDA Monitor after a reboot.

`C:\VIDAInstall\assemblies` holds symlinks to the SQL Server 2014 assemblies in the GAC. Steps 3 and 6 re-check the links and both settings on every run of `install.cmd`, step 3 before anything else, so re-running it repairs a broken setup even if the run stops later. The rest of the re-run needs the VIDA SQL Server instance (`MSSQL$VIDA`) to be running: if it cannot be reached, step 3 stops with an error after that repair instead of guessing whether VIDA is installed.

`uninstall.cmd` reverts only what the installer changed, as recorded in `HKLM\SOFTWARE\VIDA 2014D Installer`: it restores the previous `DEVPATH` or removes it, removes `developmentMode` (and `<runtime>` if the installer added it), deletes `machine.config.vida-backup` and its values in the registry key, and the key itself once nothing else is recorded in it. If nothing else changed `machine.config` in the meantime, the original file is restored byte for byte. A `developmentMode` that was present before installation is left alone, unless no system `DEVPATH` is left after uninstalling: then it would stop every .NET 2.0 program from starting (for example one left behind by an older version of this installer), so it is removed. A user-level `DEVPATH` does not keep it, since it would only help that one user. `machine.config` is reverted before `DEVPATH`, so a failure in between never leaves `developmentMode` without `DEVPATH`.

## Windows 11 24H2 and later: PowerShell 2.0

Windows 11 24H2 and later (and Windows Server 2025) no longer include PowerShell 2.0, and SQL Server 2014 setup fails without it (exit code `0x85940001`, a rule failure on the unknown feature `MicrosoftWindowsPowerShellV2`). On these versions step 1 adds the PowerShell 2.0 engine back from Microsoft's own package (`ps2DLC.zip`): it installs the engine assemblies for the OS architecture and the system locale (en-US if the package has no resources for it) into the GAC and registers the engine in `HKLM\SOFTWARE\Microsoft\PowerShell\1\PowerShellEngine`. Unlike the package's `loadGAC.ps1`, it does not import `regkeyPowerShell.reg`, which would also set the machine-wide execution policy to `Bypass`. On older Windows versions, where the feature still exists (even if disabled), nothing is changed.

The result is checked by looking for the registry values and for every installed assembly in the .NET 2.0 GAC (`%SystemRoot%\assembly`), not by starting `powershell.exe -Version 2`: on these Windows versions that prints "PowerShell 2.0 has been deprecated" and starts PowerShell 5.1 regardless. Every later run of `install.cmd` repeats the check and repairs an incomplete engine, downloading the package again if `C:\VIDAInstall` no longer has it.

Security trade-off: PowerShell 2.0 has no AMSI and no script block logging, so a program that loads the engine can use it to get around both.

`uninstall.cmd` adds the engine the same way before it removes the SQL Server instance, if it is missing then (for example after upgrading Windows to 24H2). It removes the engine again (GAC assemblies and registry values, restoring a previous `Install` value) if the installer added it and no SQL Server 2008 to 2014 instance (database engine, Analysis Services or Reporting Services) is left on the machine: setup of those versions needs it (2008 and 2008 R2 list Windows PowerShell as a prerequisite), so it is kept while such an instance exists. If some assemblies cannot be removed from the GAC, the registration is kept as well and a warning lists what is left. Either way it stays recorded in `HKLM\SOFTWARE\VIDA 2014D Installer`, so a later `uninstall.cmd` still removes it.

## SQL client aliases

VIDA setup's language pass connects through the legacy 32-bit ODBC driver (`{SQL Server}`), which can time out reaching `(local)\VIDA` (seen on Windows 11 build 26300), so installing a language other than English fails. Step 2 therefore adds the client aliases `(local)\VIDA` and `.\VIDA` pointing to the instance's local named pipe (`HKLM\SOFTWARE\Microsoft\MSSQLServer\Client\ConnectTo`, in both the 64-bit and the 32-bit registry view on x64) on every Windows version; existing aliases with other targets are left alone, and `uninstall.cmd` removes only the ones still pointing to the pipe.

## Troubleshooting

- **VIDA Monitor or VIDA Configuration closes right after starting:** Re-run `install.cmd`, then reboot. Older versions of this installer could leave `developmentMode` in `machine.config` without `DEVPATH`, which stops every .NET 2.0 program from starting; re-running sets `DEVPATH` again at the start of step 3, even if a later step fails.
- **"Internet Explorer 11 is no longer supported" when double-clicking the VIDA Monitor tray icon:** Use the `VIDA` shortcut on the desktop or in the Start Menu instead. VIDA Monitor starts `iexplore.exe` directly, which Microsoft disabled on most Windows 10 versions and on Windows 11 (Windows shows this message or opens Microsoft Edge); the shortcut opens Internet Explorer 11 through COM automation, which still works. Re-run `install.cmd` if the shortcut is missing.
- **SQL Server installation fails (step 2):** The installer prints the exit message and the component errors from SQL Server setup's summary log, followed by its path (`Summary.txt` under `Microsoft SQL Server\120\Setup Bootstrap\Log`), which has the full details.
- **SQL Server instance not reachable (step 3):** Start the `MSSQL$VIDA` service (set it to Automatic if it is disabled) and re-run `install.cmd`.
- **Uninstall warns that the SQL Server instance was not removed:** `uninstall.cmd` removes the `VIDA` instance through SQL Server setup and keeps the instance's directories and all SQL Server components if that fails, so the uninstall can be retried. If SQL Server setup is no longer on the machine (older versions of `uninstall.cmd` removed it), it uses the SQL Server Express package from step 2, downloading it again if needed. The warning names the setup log (`Summary.txt` under `Microsoft SQL Server\120\Setup Bootstrap\Log`); fix the cause and run `uninstall.cmd` again.
- **Install failed mid-way:** Re-run `install.cmd` — completed steps are skipped automatically.
- **Install log:** Check `C:\VIDAInstall\install.log` for details on failures.
- **DVD not detected:** Ensure the VIDA ISO is mounted/burned and accessible on a drive letter D–Z. The installer looks for `setup.exe` at a known path on each drive.
- **PowerShell version too low:** Windows 7 SP1 and 8.1 require [WMF 5.1](https://www.microsoft.com/en-us/download/details.aspx?id=54616) (Windows 7 needs .NET Framework 4.5.2 or later first). Windows 8 must be upgraded to 8.1.

## Project Structure

```
├── install.cmd / patch.cmd / uninstall.cmd   # Entry points (auto-elevate)
├── _bootstrap.cmd                             # PS version check + script launch
├── ps/
│   ├── install.ps1                            # Orchestrator — runs steps 01–06
│   ├── patch.ps1                              # Standalone patch
│   ├── uninstall.ps1                          # Full teardown
│   ├── _common.ps1                            # Shared state, paths, utilities
│   ├── _patch_apply.ps1                       # Patch logic (shared by 05 and patch.ps1)
│   └── 01–06_*.ps1                            # Individual step scripts
├── data/patch/                                # Bundled patch files (.class + license)
└── downloads/                                 # Cached downloads + checksums
```

- Each step script sources `_common.ps1` and is idempotent
- `_common.ps1` provides download helpers with Wayback Machine fallback, DVD auto-detection, and SQL connection settings
- Downloads use architecture-aware URL selection (x64/x86)

## Contributing

- All `.cmd` and `.ps1` files must use **CRLF** line endings
- If editing on Linux, run `unix2dos` on changed files before committing
- `.gitattributes` enforces CRLF for these file types
