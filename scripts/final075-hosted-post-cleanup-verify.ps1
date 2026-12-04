# Read-only hosted TEST post-cleanup verify. No wipe.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'POST-CLEANUP-VERIFY-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm POST-CLEANUP-VERIFY-VGFSBMMCSPHMUWEKLVBY'
}
. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_post_cleanup_verify.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }
Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Invoke-Final075SqlFile -Path $sql -ReadOnly
  Write-Host 'POST_CLEANUP_VERIFY_DONE'
} finally {
  Clear-Final075TestEnv
}
