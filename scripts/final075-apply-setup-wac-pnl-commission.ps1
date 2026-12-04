# TEST-only CREATE OR REPLACE for SETUP/WAC/P&L/commission. Hidden DB password.
# No wipe, no WAC activation, no event trigger, Production pin refused.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'APPLY-SETUP-WAC-PNL-COMMISSION-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$apply = Join-Path $Root 'supabase\run_final075_setup_wac_pnl_commission.sql'
$pre = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_preflight.sql'
$verify = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_verify.sql'
$recover = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_recover.sql'
$aclProbe = Join-Path $Root 'supabase\test\run_final075_acl_default_priv_xact.sql'
$closeVerify = Join-Path $Root 'supabase\test\run_final075_grant_close_sql_verify.sql'
foreach ($p in @($apply, $pre, $verify, $recover, $aclProbe, $closeVerify)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

$sqlText = Get-Content -LiteralPath $apply -Raw
foreach ($bad in @(
  '(?i)\bTRUNCATE\b',
  '(?i)\bDROP\s+TABLE\b',
  '(?i)\bDROP\s+SCHEMA\b',
  '(?i)CREATE\s+EVENT\s+TRIGGER',
  '(?i)wac_activation\.sql',
  'vkdoosnksmezigdrqsxx',
  '(?i)\bDELETE\s+FROM\s+public\.(orders|inventory|seller_ledger|product_cost)'
)) {
  if ($sqlText -match $bad) { throw "Refuse: apply SQL matches forbidden pattern $bad" }
}
if ($sqlText -notmatch '(?i)\bBEGIN\s*;' -or $sqlText -notmatch '(?i)\bCOMMIT\s*;') {
  throw 'Refuse: apply SQL must be one transaction (BEGIN/COMMIT)'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host '=== PREFLIGHT identity + ops snapshot ==='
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

  Invoke-Final075SqlFile -Path $pre -ReadOnly
  $opsBefore = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.order_items)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT COUNT(*) FROM public.order_payments)::text,
  COALESCE((SELECT status FROM public.wac_system_state WHERE id = true), 'missing')
);
"@
  $opsBefore = ([string]$opsBefore).Trim()
  Write-Host ("ops_before=" + $opsBefore)
  if ($opsBefore -notmatch '\|preparing$') {
    throw "Refuse: WAC status is not preparing (got '$opsBefore'). Activation SQL will not run, but refusing unexpected TEST state."
  }

  Write-Host '=== apply CREATE OR REPLACE (1) ==='
  Invoke-Final075SqlFile -Path $apply
  Write-Host '=== apply CREATE OR REPLACE (2 idempotent) ==='
  Invoke-Final075SqlFile -Path $apply

  Write-Host '=== function/ACL/ops verify ==='
  Invoke-Final075SqlFile -Path $verify -ReadOnly
  $opsAfter = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.order_items)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT COUNT(*) FROM public.order_payments)::text,
  COALESCE((SELECT status FROM public.wac_system_state WHERE id = true), 'missing')
);
"@
  $opsAfter = ([string]$opsAfter).Trim()
  Write-Host ("ops_after=" + $opsAfter)
  if ($opsAfter -ne $opsBefore) {
    throw "Refuse: ops snapshot changed after function replace before='$opsBefore' after='$opsAfter'"
  }

  Write-Host '=== ACL CREATE FUNCTION probe (ROLLBACK) ==='
  Invoke-Final075SqlFile -Path $aclProbe

  Write-Host '=== N000011/N000012 snapshot recover via accrue_item_internal ==='
  Invoke-Final075SqlFile -Path $recover

  $opsFinal = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql @"
SELECT concat_ws('|',
  (SELECT COUNT(*) FROM public.orders)::text,
  (SELECT COUNT(*) FROM public.order_items)::text,
  (SELECT COUNT(*) FROM public.seller_ledger)::text,
  (SELECT COALESCE(SUM(qty_on_hand),0) FROM public.inventory)::text,
  (SELECT COUNT(*) FROM public.order_payments)::text,
  COALESCE((SELECT status FROM public.wac_system_state WHERE id = true), 'missing')
);
"@
  $opsFinal = ([string]$opsFinal).Trim()
  Write-Host ("ops_final=" + $opsFinal)
  if ($opsFinal -ne $opsBefore) {
    throw "Refuse: recover changed ops snapshot before='$opsBefore' after='$opsFinal'"
  }

  Write-Host '=== GRANT_CLOSE_SQL_VERIFY ==='
  Invoke-Final075SqlFile -Path $closeVerify -ReadOnly
  Write-Host 'SETUP_WAC_PNL_COMMISSION_APPLY_DONE'
  Write-Host 'WAC_ACTIVATION_NOT_RUN'
  Write-Host 'GRANT_CLOSE_SQL_VERIFY_PASS'
} finally {
  Clear-Final075TestEnv
}
