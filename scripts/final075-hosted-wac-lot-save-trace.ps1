# Hosted TEST: read-only lot-save identity dump + rolled-back authenticated probe.
# No GRANT patch. No activation. Hidden DB password.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'WAC-LOT-SAVE-TRACE-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm WAC-LOT-SAVE-TRACE-VGFSBMMCSPHMUWEKLVBY'
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$trace = Join-Path $Root 'supabase\test\run_final075_wac_lot_save_trace.sql'
$probe = Join-Path $Root 'supabase\test\run_final075_wac_lot_save_probe.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_hosted_ops_recon.sql'
foreach ($p in @($trace, $probe, $recon)) { if (-not (Test-Path $p)) { throw "missing $p" } }

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== LOT SAVE TRACE ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $trace
    if ($LASTEXITCODE -ne 0) { throw "trace exit=$LASTEXITCODE" }
    Write-Host '=== OPS RECON ==='
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $recon
    if ($LASTEXITCODE -ne 0) { throw "recon exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host '=== LOT SAVE PROBE (ROLLBACK) ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $probe
  if ($LASTEXITCODE -ne 0) { throw "probe exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_WAC_LOT_SAVE_TRACE_DONE'
} finally {
  Clear-Final075TestEnv
}
