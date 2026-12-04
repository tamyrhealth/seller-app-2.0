# Read-only hosted TEST recon after cleanup FAIL. Does not wipe.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'READONLY-RECON-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm READONLY-RECON-VGFSBMMCSPHMUWEKLVBY'
}
. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_hosted_ops_readonly_recon.sql'
Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Invoke-Final075SqlFile -Path $sql -ReadOnly
} finally {
  Clear-Final075TestEnv
}
