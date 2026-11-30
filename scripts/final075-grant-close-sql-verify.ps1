# TEST-only read-only GRANT close-out. Hidden Database password. No DDL.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'GRANT-CLOSE-SQL-VERIFY-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$patchVerify = Join-Path $Root 'supabase\test\run_final075_grant_app_table_patch_verify.sql'
$internalVerify = Join-Path $Root 'supabase\test\run_final075_grant_exec_internal_verify.sql'
$aclFailclosed = Join-Path $Root 'supabase\test\final075_acl_failclosed.sql'
$publicGuard = Join-Path $Root 'supabase\test\final075_acl_public_exec_guard.sql'
$closeVerify = Join-Path $Root 'supabase\test\run_final075_grant_close_sql_verify.sql'
foreach ($p in @($patchVerify, $internalVerify, $aclFailclosed, $publicGuard, $closeVerify)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $ident = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql @"
SELECT concat_ws('|',
  current_database(),
  CASE WHEN EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='_final073b2_maintenance'
  ) THEN 'present' ELSE 'absent' END
);
"@
  $line = ([string]$ident).Trim()
  Write-Host ("identity=" + $line)
  if ($line -notmatch '^postgres\|absent$') {
    throw "Refuse: unexpected identity '$line'"
  }

  Write-Host '=== patch table/column/PUBLIC verify ==='
  Invoke-Final075SqlFile -Path $patchVerify -ReadOnly
  Write-Host '=== internals EXECUTE + pg_default_acl dump ==='
  Invoke-Final075SqlFile -Path $internalVerify -ReadOnly
  Write-Host '=== close fail-closed (signatures, secdef, default ACL) ==='
  Invoke-Final075SqlFile -Path $closeVerify -ReadOnly
  Write-Host 'GRANT_CLOSE_SQL_VERIFY_PASS'
} finally {
  Clear-Final075TestEnv
}
