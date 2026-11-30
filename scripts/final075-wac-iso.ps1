# Create/run seller_app_final075_wac_iso. Does not drop ops/e2e/setup/hosted.
$ErrorActionPreference = 'Stop'
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
$Template = 'seller_app_final075_schema'
$Target = 'seller_app_final075_wac_iso'
$Forbidden = @('seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup', 'postgres', 'seller_app_final075_schema')
$Root = Split-Path $PSScriptRoot -Parent
if ($Target -in $Forbidden) { throw 'Refuse target' }

Write-Host '=== FINAL075 WAC ISO (local only) ==='
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('$Target','$Template') AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Target;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Target TEMPLATE $Template;"
$Turi = "postgresql://postgres:postgres@127.0.0.1:54322/$Target"

$files = @(
  'supabase\test\run_final075_wac_iso_bootstrap.sql',
  'supabase\run_final075_setup_wac_pnl_commission.sql',
  'supabase\test\run_final075_default_priv_functions.sql',
  'supabase\test\run_final075_acl_default_priv_xact.sql',
  'supabase\test\run_final075_acl_global_default_priv_xact.sql',
  'supabase\test\run_final075_wac_iso_sequence.sql',
  'supabase\prod\wac_activation.sql',
  'supabase\test\run_final075_wac_iso_ops.sql'
)
foreach ($rel in $files) {
  $p = Join-Path $Root $rel
  if (-not (Test-Path $p)) { throw "missing $p" }
  Write-Host "--- $rel ---"
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $p
  if ($LASTEXITCODE -ne 0) { throw "failed $rel exit=$LASTEXITCODE" }
}
Write-Host 'WAC_ISO_SCRIPT_DONE'
