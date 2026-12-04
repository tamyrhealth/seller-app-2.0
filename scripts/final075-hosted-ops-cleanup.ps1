# Hosted TEST synthetic ops wipe. Does not activate WAC. Do not run without owner confirm.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'CLEANUP-OPS-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
. "$PSScriptRoot\final075-cleanup-sql-guards.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_hosted_ops_cleanup.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }
$text = Get-Content -LiteralPath $sql -Raw
Assert-Final075CleanupSqlText $text

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== HOSTED OPS CLEANUP (TEST pin vgfsbmmcsphmuweklvby) ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_cleanup_target','vgfsbmmcsphmuweklvby', false);" `
    -f $sql
  if ($LASTEXITCODE -ne 0) { throw "cleanup psql exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_OPS_CLEANUP_DONE'
  Write-Host 'WAC_ACTIVATION_NOT_RUN'
} finally {
  Clear-Final075TestEnv
}
