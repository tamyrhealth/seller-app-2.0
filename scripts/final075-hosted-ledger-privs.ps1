# Hosted TEST: read-only effective GRANT/RLS inspect. No DML, no patch.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'LEDGER-PRIVS-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm LEDGER-PRIVS-VGFSBMMCSPHMUWEKLVBY'
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_product_cost_ledger_privs.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }
$text = Get-Content -LiteralPath $sql -Raw
foreach ($bad in @('(?i)GRANT\s+ALL\b', '(?i)DISABLE\s+ROW\s+LEVEL', 'vkdoosnksmezigdrqsxx', '(?i)DROP\s+TABLE')) {
  if ($text -match $bad) { throw "Refuse: sql matches $bad" }
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== LEDGER/LOTS PRIVS INSPECT ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $sql
    if ($LASTEXITCODE -ne 0) { throw "inspect exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host 'HOSTED_LEDGER_PRIVS_INSPECT_PASS'
} finally {
  Clear-Final075TestEnv
}
