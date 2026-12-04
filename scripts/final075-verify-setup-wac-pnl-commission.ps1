# Read-only hosted TEST verify + P&L recon. Hidden DB password. No CREATE OR REPLACE, no recover, no wipe.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'VERIFY-SETUP-WAC-PNL-COMMISSION-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$verify = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_verify.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_pnl_recon_readonly.sql'
$closeVerify = Join-Path $Root 'supabase\test\run_final075_grant_close_sql_verify.sql'
foreach ($p in @($verify, $recon, $closeVerify)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host '=== identity ==='
  $ident = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql @"
SELECT concat_ws('|',
  current_database(),
  CASE WHEN EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='_final073b2_maintenance'
  ) THEN 'present' ELSE 'absent' END,
  CASE WHEN has_table_privilege('authenticated','public.profiles','SELECT') THEN 'true' ELSE 'false' END,
  (SELECT COUNT(*) FROM information_schema.table_privileges
    WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='SELECT')::text
);
"@
  Write-Host ("preflight=" + ([string]$ident).Trim())
  [void](Assert-Final075GrantPatchPreflight -Raw $ident)

  Write-Host '=== function/ACL/ops verify ==='
  Invoke-Final075SqlFile -Path $verify -ReadOnly

  Write-Host '=== P&L recon (read-only) ==='
  Invoke-Final075SqlFile -Path $recon -ReadOnly

  Write-Host '=== GRANT_CLOSE_SQL_VERIFY ==='
  Invoke-Final075SqlFile -Path $closeVerify -ReadOnly
  Write-Host 'SETUP_WAC_PNL_COMMISSION_VERIFY_DONE'
  Write-Host 'WAC_ACTIVATION_NOT_RUN'
  Write-Host 'GRANT_CLOSE_SQL_VERIFY_PASS'
} finally {
  Clear-Final075TestEnv
}
