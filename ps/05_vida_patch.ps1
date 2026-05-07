. "$PSScriptRoot\_common.ps1"

Write-Step '5/6' 'VIDA Patch'

$choice = Read-Host '  Apply VIDA patch? (Y/N)'
if ($choice -ne 'Y' -and $choice -ne 'y') {
    Write-Info 'Skipping VIDA patch.'
    return
}

& "$PSScriptRoot\_patch_apply.ps1"
