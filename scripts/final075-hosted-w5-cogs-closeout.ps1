# One TEST Postgres password: W5 COGS proof + ledger GRANT/RLS inspect + leftover recon.
# Read-only. No lots/orders/expenses/transfers created. No GRANT expansion.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'W5-COGS-CLOSEOUT-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm W5-COGS-CLOSEOUT-VGFSBMMCSPHMUWEKLVBY'
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$cogs = Join-Path $Root 'supabase\test\run_final075_hosted_w5_cogs_verify.sql'
$privs = Join-Path $Root 'supabase\test\run_final075_product_cost_ledger_privs.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_hosted_ops_recon.sql'
foreach ($p in @($cogs, $privs, $recon)) { if (-not (Test-Path $p)) { throw "missing $p" } }
foreach ($p in @($cogs, $privs, $recon)) {
  $text = Get-Content -LiteralPath $p -Raw
  foreach ($bad in @('(?i)GRANT\s+ALL\b', '(?i)DISABLE\s+ROW\s+LEVEL', 'vkdoosnksmezigdrqsxx', '(?i)DROP\s+TABLE', '(?i)TRUNCATE\s')) {
    if ($text -match $bad) { throw "Refuse: $p matches $bad" }
  }
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    Write-Host '=== W5 COGS VERIFY ==='
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $cogs
    if ($LASTEXITCODE -ne 0) { throw "cogs verify exit=$LASTEXITCODE" }

    Write-Host '=== LEDGER/LOTS PRIVS INSPECT ==='
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $privs
    if ($LASTEXITCODE -ne 0) { throw "privs inspect exit=$LASTEXITCODE" }

    Write-Host '=== OPS RECON ==='
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $recon
    if ($LASTEXITCODE -ne 0) { throw "recon exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host 'HOSTED_W5_COGS_CLOSEOUT_PASS'
} finally {
  Clear-Final075TestEnv
}
