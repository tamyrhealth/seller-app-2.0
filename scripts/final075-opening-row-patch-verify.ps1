# TEST-only drafts-only opening-row patch + verify. Hidden password. No dump, no WAC, no wipe.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'PATCH-OPENING-ROW-DRAFTS-ONLY-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$apply = Join-Path $Root 'supabase\test\run_final075_opening_row_drafts_only.sql'
$pre = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_preflight.sql'
$verify = Join-Path $Root 'supabase\test\run_final075_setup_wac_pnl_commission_verify.sql'
$neg = Join-Path $Root 'supabase\test\run_final075_opening_row_negatives.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_pnl_recon_readonly.sql'
$closeVerify = Join-Path $Root 'supabase\test\run_final075_grant_close_sql_verify.sql'
foreach ($p in @($apply, $pre, $verify, $neg, $recon, $closeVerify)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

$sqlText = Get-Content -LiteralPath $apply -Raw
foreach ($bad in @(
  '(?i)\bTRUNCATE\b',
  '(?i)\bDROP\s+TABLE\b',
  '(?i)\bDROP\s+SCHEMA\b',
  '(?i)\bDROP\s+DATABASE\b',
  '(?i)CREATE\s+EVENT\s+TRIGGER',
  '(?i)wac_activation\.sql',
  'vkdoosnksmezigdrqsxx',
  '(?i)\bDELETE\s+FROM\b',
  '(?i)\bINSERT\s+INTO\b',
  '(?i)\bUPDATE\s+public\.'
)) {
  if ($sqlText -match $bad) { throw "Refuse: apply SQL matches forbidden pattern $bad" }
}
if ($sqlText -notmatch '(?i)\bBEGIN\s*;' -or $sqlText -notmatch '(?i)\bCOMMIT\s*;') {
  throw 'Refuse: apply SQL must be one transaction (BEGIN/COMMIT)'
}
if ($sqlText -notmatch 'CREATE OR REPLACE FUNCTION public\.seller_ledger_is_setup_opening_row') {
  throw 'Refuse: apply SQL must replace opening-row helper'
}
if ($sqlText -match 'CREATE OR REPLACE FUNCTION public\.(admin_|seller_commission)') {
  throw 'Refuse: apply SQL is not minimal'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host '=== PREFLIGHT identity ==='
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
    throw "Refuse: WAC status is not preparing (got '$opsBefore')"
  }

  Write-Host '=== apply drafts-only opening-row helper ==='
  Invoke-Final075SqlFile -Path $apply

  Write-Host '=== function/ACL/ops verify ==='
  Invoke-Final075SqlFile -Path $verify -ReadOnly
  Write-Host '=== opening-row negatives / recon ==='
  Invoke-Final075SqlFile -Path $neg -ReadOnly
  Invoke-Final075SqlFile -Path $recon -ReadOnly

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
    throw "Refuse: ops snapshot changed before='$opsBefore' after='$opsAfter'"
  }

  Write-Host '=== GRANT_CLOSE_SQL_VERIFY ==='
  Invoke-Final075SqlFile -Path $closeVerify -ReadOnly
  Write-Host 'OPENING_ROW_DRAFTS_ONLY_PATCH_DONE'
  Write-Host 'WAC_ACTIVATION_NOT_RUN'
  Write-Host 'GRANT_CLOSE_SQL_VERIFY_PASS'
} finally {
  Clear-Final075TestEnv
}
