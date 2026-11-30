# Post-apply catalog check on hosted TEST only.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-pg.ps1"
Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $Root = Split-Path $PSScriptRoot -Parent
  Invoke-Final075SqlFile -Path (Join-Path $Root 'supabase\test\run_final075_catalog_snapshot.sql') -ReadOnly
  Write-Host '--- privilege probes ---'
  Invoke-Final075Sql -ReadOnly -Sql "SELECT COUNT(*) AS anon_table_privs FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='anon';" | Out-Host
  Invoke-Final075Sql -ReadOnly -Sql "SELECT has_table_privilege('anon','public.cities','SELECT') AS anon_sel_cities, has_table_privilege('anon','public.orders','INSERT') AS anon_ins_orders, has_schema_privilege('authenticated','public','USAGE') AS auth_usage;" | Out-Host
} finally {
  Clear-Final075TestEnv
}
