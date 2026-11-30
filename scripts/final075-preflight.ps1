# Read-only preflight against hosted TEST (vgfsbmmcsphmuweklvby) only.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-pg.ps1"
Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $sql = Join-Path (Split-Path $PSScriptRoot -Parent) 'supabase\test\run_final075_preflight.sql'
  Invoke-Final075SqlFile -Path $sql -ReadOnly
} finally {
  Clear-Final075TestEnv
}
