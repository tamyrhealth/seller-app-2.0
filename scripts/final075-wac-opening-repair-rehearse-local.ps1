# Local rehearsal: cleanup clone -> SETUP/W10/apply -> reset negatives -> cancel -> reset -> apply -> activate.
# postgres/origin, not superuser, not replica. Does not touch hosted/ops/e2e.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'REHEARSE-WAC-OPENING-REPAIR-LOCAL') {
  throw 'Refuse: pass -Confirm REHEARSE-WAC-OPENING-REPAIR-LOCAL'
}

$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres?sslmode=disable'
$Src = 'seller_app_final075_post_patch_restore'
$Target = 'seller_app_final075_wac_repair_rehearse'
$Forbidden = @(
  'seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup', 'postgres',
  'seller_app_final075_schema', 'seller_app_final075_wac_iso', 'seller_app_final073b2_verify',
  'seller_app_final075_w2_restore', 'seller_app_final075_post_patch_restore',
  'seller_app_final075_cleanup_rehearse', 'seller_app_final075_seed'
)
if ($Target -in $Forbidden -or $Src -in $Forbidden[0..3]) { throw 'Refuse protected database' }

$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'final075-cleanup-sql-guards.ps1')
$cleanup = Join-Path $Root 'supabase\test\run_final075_hosted_ops_cleanup.sql'
Assert-Final075CleanupSqlText (Get-Content -LiteralPath $cleanup -Raw)

function Invoke-RepairSql {
  param([string]$Rel, [switch]$ExpectFail, [string[]]$Extra)
  $p = Join-Path $Root $Rel
  if (-not (Test-Path $p)) { throw "missing $p" }
  Write-Host "--- $Rel ---"
  $args = @('--set', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose') + @($Extra) + @('-f', $p)
  & $Psql $script:Uri @args
  $code = [int]$LASTEXITCODE
  if ($ExpectFail) {
    if ($code -eq 0) { throw "expected FAIL $Rel" }
    Write-Host ("NEG_PASS " + $Rel + " exit=" + $code)
    return
  }
  if ($code -ne 0) { throw "psql exit=$code file=$Rel" }
}

function Get-RepairInteg {
  $q = @"
SELECT concat_ws('|',
  current_setting('session_replication_role'),
  (SELECT COUNT(*)::text FROM pg_constraint WHERE contype='f' AND connamespace='public'::regnamespace),
  (SELECT COUNT(*)::text FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgconstraint=0 AND t.tgenabled='O'),
  (SELECT COUNT(*)::text FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgconstraint=0 AND t.tgenabled <> 'O'),
  (SELECT COUNT(*)::text FROM pg_policies WHERE schemaname='public'),
  (SELECT COUNT(*)::text FROM information_schema.role_table_grants WHERE table_schema='public'),
  (SELECT COUNT(*)::text FROM public.orders),
  (SELECT COUNT(*)::text FROM public.order_payments),
  (SELECT COUNT(*)::text FROM public.seller_ledger),
  (SELECT COALESCE(SUM(qty_on_hand),0)::text FROM public.inventory)
);
"@
  return ([string](& $Psql $script:Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c $q)).Trim()
}

Write-Host "=== clone $Src -> $Target ==="
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('$Target','$Src') AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Target;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Target TEMPLATE $Src;"
$script:Uri = "postgresql://postgres:postgres@127.0.0.1:54322/${Target}?sslmode=disable"

$role = ([string](& $Psql $script:Uri -P pager=off -q -t -A -c "SELECT concat_ws('|', current_user, rolsuper::text, current_setting('session_replication_role')) FROM pg_roles WHERE rolname = current_user;")).Trim()
Write-Host ("repair_role=" + $role)
if ($role -notmatch '^postgres\|false\|origin$') { throw "must be non-super postgres/origin (got $role)" }

Write-Host '=== local cleanup (clone only) ==='
& $Psql $script:Uri --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
  -c "SELECT set_config('app.final075_cleanup_target','vgfsbmmcsphmuweklvby', false);" `
  -f $cleanup
if ($LASTEXITCODE -ne 0) { throw "local cleanup failed" }

$integ0 = Get-RepairInteg
Write-Host ("integ_after_cleanup=" + $integ0)

Invoke-RepairSql 'supabase\test\run_final075_wac_repair_rehearse_bootstrap.sql'
Invoke-RepairSql 'supabase\test\run_final075_wac_repair_rehearse_sequence.sql'

Write-Host '=== NEG reset while live sale exists ==='
Invoke-RepairSql 'supabase\test\run_final075_wac_opening_reset_hosted.sql' -ExpectFail -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)

Invoke-RepairSql 'supabase\test\run_final075_wac_repair_rehearse_cancel.sql'

Write-Host '=== NEG reset without GUC ==='
Invoke-RepairSql 'supabase\test\run_final075_wac_opening_reset_hosted.sql' -ExpectFail

Write-Host '=== rollback probe (ledger must survive) ==='
& $Psql $script:Uri --set ON_ERROR_STOP=1 -c @"
BEGIN;
DELETE FROM public.product_cost_events;
DELETE FROM public.product_cost_ledger;
ROLLBACK;
SELECT COUNT(*) AS ledger_after_rollback FROM public.product_cost_ledger;
"@
$led = ([string](& $Psql $script:Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c "SELECT COUNT(*) FROM public.product_cost_ledger;")).Trim()
if ($led -ne '6') { throw "rollback lost ledger count=$led" }
Write-Host 'ROLLBACK_PROBE_PASS'

$integBefore = Get-RepairInteg
Write-Host ("integ_before_reset=" + $integBefore)

Write-Host '=== opening reset ==='
Invoke-RepairSql 'supabase\test\run_final075_wac_opening_reset_hosted.sql' -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)

$integAfter = Get-RepairInteg
Write-Host ("integ_after_reset=" + $integAfter)
$a = $integBefore.Split('|')
$b = $integAfter.Split('|')
if ($a.Length -ne $b.Length) { throw 'integ shape mismatch' }
for ($i = 0; $i -le 5; $i++) {
  if ($a[$i] -ne $b[$i]) { throw "schema/ACL/trigger drift field $i $($a[$i]) -> $($b[$i])" }
}
for ($i = 6; $i -le 9; $i++) {
  if ($a[$i] -ne $b[$i]) { throw "ops row drift field $i $($a[$i]) -> $($b[$i]) (reset must not touch orders/payments/commission/qty)" }
}

Write-Host '=== reset idempotent ==='
Invoke-RepairSql 'supabase\test\run_final075_wac_opening_reset_hosted.sql' -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)

Invoke-RepairSql 'supabase\test\run_final075_wac_repair_rehearse_reapply.sql'
Invoke-RepairSql 'supabase\test\run_final075_wac_activation_hosted_preflight.sql' -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)
Invoke-RepairSql 'supabase\test\run_final075_wac_activation_hosted.sql' -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)

Write-Host '=== NEG second activate ==='
Invoke-RepairSql 'supabase\test\run_final075_wac_activation_hosted.sql' -ExpectFail -Extra @(
  '-c', "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"
)

$st = ([string](& $Psql $script:Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c "SELECT status FROM public.wac_system_state WHERE id=true;")).Trim()
if ($st -ne 'active') { throw "WAC status=$st" }
Write-Host 'WAC_OPENING_REPAIR_REHEARSE_LOCAL_PASS'
