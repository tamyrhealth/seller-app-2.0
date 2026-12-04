# Hosted TEST: definer patch for deferred lot balance trigger + JWT commit proof + void duplicate freight.
# No table GRANT to authenticated. No RLS/constraint disable. Hidden DB password.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'WAC-LOT-DEFERRED-FIX-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm WAC-LOT-DEFERRED-FIX-VGFSBMMCSPHMUWEKLVBY'
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$patch = Join-Path $Root 'supabase\test\run_final075_wac_lot_balance_protect_definer_patch.sql'
$commit = Join-Path $Root 'supabase\test\run_final075_wac_lot_jwt_commit.sql'
$void = Join-Path $Root 'supabase\test\run_final075_hosted_dup_expense_void.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_hosted_ops_recon.sql'
foreach ($p in @($patch, $commit, $void, $recon)) { if (-not (Test-Path $p)) { throw "missing $p" } }

$text = Get-Content -LiteralPath $patch -Raw
foreach ($bad in @('(?i)GRANT\s+ALL\b', '(?i)DISABLE\s+ROW\s+LEVEL', '(?i)DROP\s+TRIGGER\s+\S', '(?i)DROP\s+CONSTRAINT\s+\S', 'vkdoosnksmezigdrqsxx')) {
  if ($text -match $bad) { throw "Refuse: patch matches $bad" }
}
if ($text -match "(?i)GRANT\s+.+\s+TO\s+(PUBLIC|anon)(\b|$)") {
  throw 'Refuse: patch must not GRANT to PUBLIC/anon'
}
if ($text -match "(?i)GRANT\s+(ALL|SELECT|INSERT|UPDATE|DELETE).+ON\s+TABLE.+TO\s+authenticated") {
  throw 'Refuse: patch must not GRANT table privileges to authenticated'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== DEFERRED DEFINER PATCH ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $patch
  if ($LASTEXITCODE -ne 0) { throw "patch exit=$LASTEXITCODE" }
  Write-Host '=== JWT COMMIT SAVE/RECEIVE ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -f $commit
  if ($LASTEXITCODE -ne 0) { throw "jwt commit exit=$LASTEXITCODE" }
  Write-Host '=== VOID DUPLICATE FREIGHT ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -f $void
  if ($LASTEXITCODE -ne 0) { throw "void exit=$LASTEXITCODE" }
  Write-Host '=== OPS RECON ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $recon
    if ($LASTEXITCODE -ne 0) { throw "recon exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host 'HOSTED_WAC_LOT_DEFERRED_FIX_PASS'
} finally {
  Clear-Final075TestEnv
}
