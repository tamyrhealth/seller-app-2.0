# Local rehearsal of hosted ops cleanup + operational-data restore. Not ops/e2e/iso/hosted.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'REHEARSE-CLEANUP-LOCAL-POST-PATCH') {
  throw 'Refuse: pass -Confirm REHEARSE-CLEANUP-LOCAL-POST-PATCH'
}

$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$RestoreExe = 'C:\Program Files\PostgreSQL\17\bin\pg_restore.exe'
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres?sslmode=disable'
# Local postgres is not superuser; replica/FK-skip restore needs supabase_admin.
$AdminSuper = 'postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres?sslmode=disable'
$Src = 'seller_app_final075_post_patch_restore'
$Target = 'seller_app_final075_cleanup_rehearse'
$Forbidden = @(
  'seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup', 'postgres',
  'seller_app_final075_schema', 'seller_app_final075_wac_iso', 'seller_app_final073b2_verify',
  'seller_app_final075_w2_restore', 'seller_app_final075_post_patch_restore'
)
if ($Target -in $Forbidden -or $Src -in @('seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_final075_wac_iso')) {
  throw 'Refuse protected database'
}

$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'final075-cleanup-sql-guards.ps1')
$sql = Join-Path $Root 'supabase\test\run_final075_hosted_ops_cleanup.sql'
$DumpPath = Join-Path $env:LOCALAPPDATA 'seller-app-final075-backups\vgfsbmmcsphmuweklvby_post_patch_20261204-124749.dump'
$ExpectedSha = 'FD94917A97EBC6106709740F562793F95EB8DD8D1062F76F27E1F0E113EBF66A'
if (-not (Test-Path $sql) -or -not (Test-Path $DumpPath)) { throw 'missing cleanup sql or post-patch dump' }
Assert-Final075CleanupSqlText (Get-Content -LiteralPath $sql -Raw)
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $DumpPath).Hash
if ($hash -ne $ExpectedSha) { throw "dump SHA mismatch $hash" }

$exists = & $Psql $Admin -P pager=off -q -t -A -c "SELECT 1 FROM pg_database WHERE datname='$Src';"
if (([string]$exists).Trim() -ne '1') { throw "source $Src missing" }
$SrcUri = "postgresql://postgres:postgres@127.0.0.1:54322/${Src}?sslmode=disable"
$fkSrc = & $Psql $SrcUri -P pager=off -q -t -A -c "SELECT COUNT(*) FROM pg_constraint WHERE contype='f' AND connamespace='public'::regnamespace;"
$fkSrc = ([string]$fkSrc).Trim()

Write-Host "=== clone $Src -> $Target ==="
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('$Target','$Src') AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Target;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Target TEMPLATE $Src;"
$Uri = "postgresql://postgres:postgres@127.0.0.1:54322/${Target}?sslmode=disable"
$UriSuper = "postgresql://supabase_admin:postgres@127.0.0.1:54322/${Target}?sslmode=disable"

Write-Host '=== cleanup SQL as local postgres (origin, not supabase_admin) ==='
$role = & $Psql $Uri -P pager=off -q -t -A -c "SELECT concat_ws('|', current_user, rolsuper::text, current_setting('session_replication_role')) FROM pg_roles WHERE rolname = current_user;"
$role = ([string]$role).Trim()
Write-Host ("cleanup_role=" + $role)
if ($role -notmatch '^postgres\|false\|origin$') { throw "rehearsal must run as non-super postgres/origin (got $role)" }
& $Psql $Uri -P pager=off --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
  -c "SELECT set_config('app.final075_cleanup_target','vgfsbmmcsphmuweklvby', false);" `
  -f $sql
if ($LASTEXITCODE -ne 0) { throw "cleanup rehearsal failed exit=$LASTEXITCODE" }

$after = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT operations_mode FROM public.accounting_settings WHERE id=true),
  (SELECT status FROM public.wac_system_state WHERE id=true),
  (SELECT COUNT(*) FROM public.cities)::text,
  (SELECT COUNT(*) FROM public.products)::text,
  (SELECT COUNT(*) FROM public.seller_tariff_assignments)::text
);
"@
$after = ([string]$after).Trim()
Write-Host ("cleanup_after=" + $after)
if ($after -notmatch '^0\|0\|0\|legacy\|preparing\|3\|6\|') {
  throw "cleanup after mismatch $after"
}
$integ = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c @"
SELECT concat_ws('|',
  current_setting('session_replication_role'),
  (SELECT COUNT(*)::text FROM pg_trigger t
     JOIN pg_class c ON c.oid=t.tgrelid
     JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgconstraint=0 AND t.tgenabled <> 'O'),
  (SELECT COUNT(*)::text FROM pg_constraint WHERE contype='f' AND connamespace='public'::regnamespace),
  (SELECT COUNT(*)::text FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r')
);
"@
$integ = ([string]$integ).Trim()
Write-Host ("cleanup_integ=" + $integ)
if ($integ -ne ("origin|0|$fkSrc|" + ($integ.Split('|')[3]))) {
  if ($integ -notmatch ('^origin\|0\|' + [regex]::Escape($fkSrc) + '\|')) {
    throw "trigger/FK integrity after wipe failed $integ expected fk=$fkSrc"
  }
}
Write-Host 'CLEANUP_REHEARSE_WIPE_OK'

Write-Host '=== restore operational DATA only (no ACL/schema/auth) ==='
$OutDir = Join-Path $env:LOCALAPPDATA 'seller-app-final075-backups'
$toc = & $RestoreExe --list $DumpPath
$list = Join-Path $OutDir 'post_patch_ops_data.list'
$keep = New-Object System.Collections.Generic.List[string]
$allow = @(
  'action_logs','assistant_chats','assistant_generations','assistant_messages',
  'assistant_order_drafts','assistant_stock_transfer_drafts','client_operations',
  'finance_expense_events','finance_expenses','historical_import_batches','historical_import_keys',
  'inventory','inventory_movements','missed_order_requests',
  'opening_activation_audit','opening_debt_drafts','opening_preorder_drafts','opening_seller_drafts',
  'opening_stock_drafts','opening_transfer_drafts','order_items','order_payments','orders',
  'product_cost_events','product_cost_ledger','purchase_lot_charges','purchase_lot_items',
  'purchase_lot_true_up_items','purchase_lot_true_ups','purchase_lots',
  'seller_goods_issue_items','seller_goods_issues','seller_ledger','seller_missing_rate_restore_events',
  'stock_transfer_events','stock_transfer_items','stock_transfers','user_active_sessions',
  'accounting_settings','wac_system_state'
)
foreach ($line in $toc) {
  if ($line -match '^;') { [void]$keep.Add($line); continue }
  if ($line -match '\sSEQUENCE SET public (orders_order_number_seq|stock_transfers_number_seq|seller_goods_issues_number_seq|assistant_chats_chat_number_seq)\s') {
    [void]$keep.Add($line); continue
  }
  foreach ($t in $allow) {
    if ($line -match ("\sTABLE DATA public $t\s")) { [void]$keep.Add($line); break }
  }
}
Set-Content -LiteralPath $list -Value $keep -Encoding UTF8
Write-Host ("ops_data_toc=" + $keep.Count)

$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
# session_replication_role does not survive a new psql/pg_restore process; pin it on the DB.
& $Psql $AdminSuper -P pager=off --set ON_ERROR_STOP=1 -c "ALTER DATABASE $Target SET session_replication_role = replica;"
& $Psql $AdminSuper -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$Target' AND pid <> pg_backend_pid();"
& $Psql $UriSuper -P pager=off --set ON_ERROR_STOP=1 -c "SHOW session_replication_role; DELETE FROM public.accounting_settings; DELETE FROM public.wac_system_state;"
& $RestoreExe --no-owner --no-acl --data-only --use-list=$list --dbname=$UriSuper $DumpPath 2>&1 |
  Tee-Object -FilePath (Join-Path $OutDir 'post_patch_ops_data.restore.log') | Out-Null
$rc = $LASTEXITCODE
& $Psql $AdminSuper -P pager=off --set ON_ERROR_STOP=1 -c "ALTER DATABASE $Target RESET session_replication_role;"
& $Psql $AdminSuper -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$Target' AND pid <> pg_backend_pid();"
$ErrorActionPreference = $prev
if ($rc -ne 0) { throw "ops data restore exit=$rc" }

$ops = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.order_items)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT COUNT(*) FROM public.order_payments)::text,
  COALESCE((SELECT status FROM public.wac_system_state WHERE id=true),'missing')
);
"@
$ops = ([string]$ops).Trim()
Write-Host ("restored_ops=" + $ops)
if ($ops -ne '13|13|14|528.000|17|preparing') {
  throw "ops data restore recon failed $ops"
}
$mode = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c "SELECT operations_mode FROM public.accounting_settings WHERE id=true;"
$mode = ([string]$mode).Trim()
Write-Host ("restored_mode=" + $mode)
if ($mode -ne 'active') { throw "accounting_settings rollback failed mode=$mode" }
$integ2 = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c @"
SELECT concat_ws('|',
  current_setting('session_replication_role'),
  (SELECT COUNT(*)::text FROM pg_trigger t
     JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
     WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgconstraint=0 AND t.tgenabled <> 'O'),
  (SELECT COUNT(*)::text FROM pg_constraint WHERE contype='f' AND connamespace='public'::regnamespace)
);
"@
$integ2 = ([string]$integ2).Trim()
Write-Host ("restore_integ=" + $integ2)
if ($integ2 -notmatch ('^origin\|0\|' + [regex]::Escape($fkSrc) + '$')) {
  throw "trigger/FK integrity after ops-data restore failed $integ2"
}
Write-Host 'OPS_DATA_RESTORE_OK'
Write-Host 'NOT_A_FULL_ACL_RLS_ROLLBACK'
Write-Host 'WAC_ACTIVATION_NOT_RUN'
