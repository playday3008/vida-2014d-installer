$ErrorActionPreference = 'Stop'

# --- Elevate to admin if needed ---
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $proc = Start-Process powershell -ArgumentList "-ExecutionPolicy Bypass -NoProfile -File `"$PSCommandPath`"" -Verb RunAs -Wait -PassThru
    exit $proc.ExitCode
}

# --- Gather disk info ---
$cPart   = Get-Partition -DriveLetter C
$diskNum = $cPart.DiskNumber
$disk    = Get-Disk -Number $diskNum
$isGPT   = $disk.PartitionStyle -eq 'GPT'

Write-Host "Disk $diskNum - $([math]::Round($disk.Size / 1GB, 1)) GB - $($disk.PartitionStyle)"
Write-Host "C: partition - $([math]::Round($cPart.Size / 1GB, 1)) GB"
Write-Host ""

# --- Check unallocated space ---
if ($disk.LargestFreeExtent -lt 100MB) {
    Write-Host "No significant unallocated space on disk $diskNum. Nothing to do."
    exit 0
}
Write-Host "Unallocated: $([math]::Round($disk.LargestFreeExtent / 1GB, 2)) GB"
Write-Host ""

# --- Can C: already extend directly? ---
$supported = Get-PartitionSupportedSize -DriveLetter C
$canGrow   = $supported.SizeMax - $cPart.Size

if ($canGrow -gt 100MB) {
    Write-Host "C: can extend directly - no partition blocking."
    Resize-Partition -DriveLetter C -Size $supported.SizeMax
    Write-Host "C: extended to $([math]::Round($supported.SizeMax / 1GB, 1)) GB"
    exit 0
}

# --- Find recovery partition after C: that blocks extension ---
$partitions = Get-Partition -DiskNumber $diskNum | Sort-Object Offset
$recovery   = $partitions | Where-Object {
    $_.Offset -gt $cPart.Offset -and $_.Type -eq 'Recovery'
} | Select-Object -First 1

if (-not $recovery) {
    Write-Host "ERROR: Unallocated space exists but a non-recovery partition blocks C:."
    Write-Host "       Manual intervention required. Current layout:"
    $partitions | Format-Table PartitionNumber, Type, `
        @{N='SizeGB';E={[math]::Round($_.Size/1GB,2)}}, `
        @{N='OffsetGB';E={[math]::Round($_.Offset/1GB,2)}}
    exit 1
}

$recSize    = $recovery.Size
$recPartNum = $recovery.PartitionNumber

Write-Host "Recovery partition #$recPartNum ($([math]::Round($recSize / 1MB)) MB) blocks C: extension."
Write-Host ""
Write-Host "Plan:"
Write-Host "  1. Disable WinRE"
Write-Host "  2. Delete recovery partition (diskpart override)"
Write-Host "  3. Extend C:"
Write-Host "  4. Recreate recovery at end of disk"
Write-Host "  5. Re-enable WinRE"
Write-Host ""

# --- Step 1: Disable WinRE ---
Write-Host "[1/5] Disabling Windows Recovery Environment..."
reagentc /disable 2>&1 | ForEach-Object { Write-Host "       $_" }

# --- Step 2: Delete recovery partition via diskpart ---
Write-Host "[2/5] Deleting recovery partition #$recPartNum..."
$dpDelete = @"
select disk $diskNum
select partition $recPartNum
delete partition override
"@
$dpDelete | diskpart 2>&1 | Where-Object { $_ -match '\S' } | ForEach-Object { Write-Host "       $_" }
Update-Disk -Number $diskNum

try {
    # --- Step 3: Extend C: (leave room for new recovery at end) ---
    Write-Host "[3/5] Extending C: partition..."
    $newMax       = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
    $newCSize     = $newMax - $recSize - 2MB
    $skipRecovery = $false

    if ($newCSize -lt $cPart.Size) {
        Write-Host "       WARNING: Not enough room to recreate recovery. Using all space for C:."
        $newCSize = $newMax
        $skipRecovery = $true
    }

    Resize-Partition -DriveLetter C -Size $newCSize
    Write-Host "       C: extended to $([math]::Round($newCSize / 1GB, 1)) GB"

    if ($skipRecovery) {
        Write-Host "[4/5] Skipped - no space for recovery partition."
        Write-Host "[5/5] Skipped."
    } else {
        # --- Step 4: Create new recovery partition at end ---
        Write-Host "[4/5] Creating recovery partition at end of disk..."
        $newRec    = New-Partition -DiskNumber $diskNum -UseMaximumSize -AssignDriveLetter:$false
        $newRecNum = $newRec.PartitionNumber
        Format-Volume -Partition $newRec -FileSystem NTFS -NewFileSystemLabel "Recovery" -Confirm:$false | Out-Null

        if ($isGPT) {
            $dpAttrs = @"
select disk $diskNum
select partition $newRecNum
set id=de94bba4-06d1-4d40-a16a-bfd50179d6ac override
gpt attributes=0x8000000000000001
"@
        } else {
            $dpAttrs = @"
select disk $diskNum
select partition $newRecNum
set id=27
"@
        }
        $dpAttrs | diskpart 2>&1 | Where-Object { $_ -match '\S' } | ForEach-Object { Write-Host "       $_" }

        # --- Step 5: Re-enable WinRE ---
        Write-Host "[5/5] Re-enabling Windows Recovery Environment..."
        $ErrorActionPreference = 'Continue'
        reagentc /enable 2>&1 | ForEach-Object { Write-Host "       $_" }
        if ($LASTEXITCODE -ne 0) {
            Write-Host "       WARNING: Could not re-enable WinRE. Non-critical for a VM."
            Write-Host "       Run manually later: reagentc /enable"
        }
    }
} catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)"
    Write-Host ""
    Write-Host "Recovery partition was deleted but resize/recreate failed."
    Write-Host "WinRE image preserved at: $env:SystemRoot\System32\Recovery\Winre.wim"
    Write-Host ""
    try {
        $fallbackMax = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
        if ($fallbackMax -gt $cPart.Size) {
            Write-Host "Extending C: with all available space..."
            Resize-Partition -DriveLetter C -Size $fallbackMax
            Write-Host "C: extended to $([math]::Round($fallbackMax / 1GB, 1)) GB (without recovery partition)"
        }
    } catch {
        Write-Host "Could not extend C: partition: $($_.Exception.Message)"
    }
    Write-Host ""
    Write-Host "Attempting to re-enable WinRE..."
    $ErrorActionPreference = 'Continue'
    reagentc /enable 2>&1 | ForEach-Object { Write-Host "       $_" }
    Write-Host "The system is bootable. Recovery partition may need manual recreation."
    exit 1
}

# --- Summary ---
Write-Host ""
Write-Host "Done. Final layout:"
Get-Partition -DiskNumber $diskNum | Sort-Object Offset | Format-Table PartitionNumber, Type, `
    @{N='SizeGB';E={[math]::Round($_.Size/1GB,2)}}, `
    @{N='OffsetGB';E={[math]::Round($_.Offset/1GB,2)}}
