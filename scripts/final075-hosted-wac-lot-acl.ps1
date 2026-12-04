# Hosted TEST: inspect + patch lot SECURITY DEFINER internals and owner table DML.
# No authenticated/anon table GRANT. Hidden DB password.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'WAC-LOT-ACL-VGFSBMMCSPHMUWEKLVBY') {
  throw 'Refuse: pass -Confirm WAC-LOT-ACL-VGFSBMMCSPHMUWEKLVBY'
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$insp = Join-Path $Root 'supabase\test\run_final075_wac_lot_acl_inspect.sql'
$patch = Join-Path $Root 'supabase\test\run_final075_wac_lot_definer_acl_patch.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_hosted_ops_recon.sql'
foreach ($p in @($insp, $patch, $recon)) { if (-not (Test-Path $p)) { throw "missing $p" } }
$text = Get-Content -LiteralPath $patch -Raw
foreach ($bad in @('(?i)GRANT\s+ALL\b', '(?i)DISABLE\s+ROW\s+LEVEL', 'vkdoosnksmezigdrqsxx')) {
  if ($text -match $bad) { throw "Refuse: patch matches $bad" }
}
if ($text -match "(?i)GRANT\s+.+\s+TO\s+(PUBLIC|anon)(\b|$)") {
  throw 'Refuse: patch must not GRANT to PUBLIC/anon'
}
if ($text -match "(?i)GRANT\s+(ALL|SELECT|INSERT|UPDATE|DELETE).+ON\s+TABLE.+TO\s+authenticated") {
  throw 'Refuse: patch must not GRANT table DML/SELECT expansion to authenticated'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== LOT ACL INSPECT ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $insp
    if ($LASTEXITCODE -ne 0) { throw "inspect exit=$LASTEXITCODE" }
    Write-Host '=== OPS RECON ==='
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $recon
    if ($LASTEXITCODE -ne 0) { throw "recon exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host '=== LOT DEFINER ACL PATCH ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $patch
  if ($LASTEXITCODE -ne 0) { throw "patch exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_WAC_LOT_ACL_PATCH_PASS'
} finally {
  Clear-Final075TestEnv
}
