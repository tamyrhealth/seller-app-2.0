# Local-only: future WAC lot migrations refuse maintenance lock and keep API lot GRANT closed.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'WAC-FUTURE-MIG-LOCAL-REHEARSE') { throw 'Refuse: pass -Confirm WAC-FUTURE-MIG-LOCAL-REHEARSE' }

$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
$Template = 'seller_app_final075_schema'
$Db = 'seller_app_final075_wac_mig_rehearse'
$Root = Split-Path $PSScriptRoot -Parent
$M1 = Join-Path $Root 'supabase\migrations\20261204180000_wac_lot_internal_definer_acl.sql'
$M2 = Join-Path $Root 'supabase\migrations\20261204190000_wac_lot_balance_protect_definer.sql'
foreach ($p in @($M1, $M2)) { if (-not (Test-Path $p)) { throw "missing $p" } }
if ($Admin -match 'vgfsbmmcsphmuweklvby' -or $Admin -match 'vkdoosnksmezigdrqsxx') { throw 'Refuse hosted' }

function Invoke-ExpectedFail([string[]]$Args, [string]$MustMatch, [string]$Label) {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $out = (& $Psql @Args 2>&1 | ForEach-Object { $_.ToString() }) -join "`n"
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  if ($code -eq 0) { throw "$Label : expected non-zero. out=$out" }
  if ($out -notmatch $MustMatch) { throw "$Label : expected /$MustMatch/ got: $out" }
  Write-Host "$Label PASS"
}

Write-Host '=== CREATE MIG REHEARSE DB ==='
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Db' AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Db;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Db TEMPLATE $Template;"
$Turi = "postgresql://postgres:postgres@127.0.0.1:54322/$Db"
try {
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "CREATE TABLE public._final073b2_maintenance (id int PRIMARY KEY);"
  if ($LASTEXITCODE -ne 0) { throw 'lock table create failed' }
  Invoke-ExpectedFail -Args @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-f', $M1) -MustMatch 'production maintenance lock table present' -Label 'NEG_LOCK_180000'
  Invoke-ExpectedFail -Args @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-f', $M2) -MustMatch 'production maintenance lock table present' -Label 'NEG_LOCK_190000'
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "DROP TABLE public._final073b2_maintenance;"
  if ($LASTEXITCODE -ne 0) { throw 'lock drop failed' }

  Write-Host '=== APPLY FUTURE MIGS ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $M1
  if ($LASTEXITCODE -ne 0) { throw "m1 exit=$LASTEXITCODE" }
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $M2
  if ($LASTEXITCODE -ne 0) { throw "m2 exit=$LASTEXITCODE" }

  $q = @"
SELECT CASE
  WHEN has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT')
    OR has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT')
    THEN 'FAIL_LOTS_GRANT'
  WHEN has_function_privilege('authenticated', 'public.wac_lot_balance_protect()', 'EXECUTE')
    THEN 'FAIL_TRIGGER_EXEC'
  WHEN NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.wac_lot_balance_protect()'::regprocedure)
    THEN 'FAIL_NOT_DEFINER'
  WHEN to_regprocedure('public.wac_lot_reallocate(uuid)') IS NOT NULL
    AND has_function_privilege('authenticated', 'public.wac_lot_reallocate(uuid)', 'EXECUTE')
    THEN 'FAIL_REALLOCATE_EXEC'
  ELSE 'WAC_FUTURE_MIG_REHEARSE_OK'
END AS verdict;
"@
  $out = & $Psql $Turi -P pager=off -t -A -c $q
  if ($out -notmatch 'WAC_FUTURE_MIG_REHEARSE_OK') { throw "verdict=$out" }
  Write-Host 'WAC_FUTURE_MIG_LOCAL_REHEARSE_PASS'
}
finally {
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Db' AND pid <> pg_backend_pid();" | Out-Null
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Db;"
}
