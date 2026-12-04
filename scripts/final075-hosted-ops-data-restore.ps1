# Restore wiped operational TABLE DATA onto hosted TEST from the post-patch dump.
# Does not restore ACL, RLS, auth, schema, or functions. Not a full cluster rollback.
# Do not run unless wipe must be reversed. Never ALTER DATABASE postgres.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'RESTORE-OPS-DATA-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
$RestoreExe = 'C:\Program Files\PostgreSQL\17\bin\pg_restore.exe'
$DumpPath = Join-Path $env:LOCALAPPDATA 'seller-app-final075-backups\vgfsbmmcsphmuweklvby_post_patch_20261204-124749.dump'
$ExpectedSha = 'FD94917A97EBC6106709740F562793F95EB8DD8D1062F76F27E1F0E113EBF66A'
if (-not (Test-Path $DumpPath)) { throw 'missing post-patch dump' }
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $DumpPath).Hash
if ($hash -ne $ExpectedSha) { throw "dump SHA mismatch $hash" }

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs

  $gate = Invoke-Final075Sql -TuplesOnly -Sql @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT operations_mode FROM public.accounting_settings WHERE id=true),
  (SELECT status FROM public.wac_system_state WHERE id=true),
  CASE WHEN EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='_final073b2_maintenance') THEN 'lock' ELSE 'nolock' END
);
"@
  $gate = ([string]$gate).Trim()
  Write-Host ("pre_restore_gate=" + $gate)
  if ($gate -notmatch '^0\|0\|legacy\|preparing\|nolock$') {
    throw "Refuse: ops-data restore only after clean wipe (got $gate)"
  }

  $OutDir = Join-Path $env:LOCALAPPDATA 'seller-app-final075-backups'
  $toc = & $RestoreExe --list $DumpPath
  $list = Join-Path $OutDir 'hosted_post_patch_ops_data.list'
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

  # Same session replica for singleton DELETE. Do not ALTER DATABASE postgres.
  & $psql @conn --set ON_ERROR_STOP=1 -c @"
SELECT set_config('session_replication_role','replica', false);
DELETE FROM public.accounting_settings;
DELETE FROM public.wac_system_state;
SELECT set_config('session_replication_role','origin', false);
"@
  if ($LASTEXITCODE -ne 0) { throw "singleton delete failed" }

  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  & $RestoreExe --no-owner --no-acl --data-only --disable-triggers --use-list=$list --dbname=postgres $DumpPath 2>&1 |
    Tee-Object -FilePath (Join-Path $OutDir 'hosted_post_patch_ops_data.restore.log') | Out-Null
  $rc = $LASTEXITCODE
  $ErrorActionPreference = $prev
  if ($rc -ne 0) { throw "hosted ops data restore exit=$rc" }

  $ops = Invoke-Final075Sql -TuplesOnly -Sql @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.order_items)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT COUNT(*) FROM public.order_payments)::text,
  (SELECT operations_mode FROM public.accounting_settings WHERE id=true),
  COALESCE((SELECT status FROM public.wac_system_state WHERE id=true),'missing')
);
"@
  $ops = ([string]$ops).Trim()
  Write-Host ("restored_ops=" + $ops)
  if ($ops -ne '13|13|14|528.000|17|active|preparing') {
    throw "hosted ops data restore recon failed $ops"
  }
  Write-Host 'HOSTED_OPS_DATA_RESTORE_DONE'
  Write-Host 'NOT_A_FULL_ACL_RLS_ROLLBACK'
} finally {
  Clear-Final075TestEnv
}
