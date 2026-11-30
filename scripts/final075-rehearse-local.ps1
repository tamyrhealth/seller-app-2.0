# Apply public schema-only dump onto a clean local DB and compare to seller_app_final073b2_verify.
# Never connects to hosted production or TEST. Does not touch ops/e2e/setup.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
$Verify = 'seller_app_final073b2_verify'
$Target = 'seller_app_final075_schema'
$Forbidden = @('seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup', 'postgres')

if ($Target -in $Forbidden) { throw 'Refuse target' }

Write-Host '=== FINAL-07.4.1 local schema rehearsal ==='
& "$PSScriptRoot\final075-prepare-schema-dump.ps1"

$schema = Join-Path $Root 'supabase\test\_generated\public_schema.sql'
$stub = Join-Path $Root 'supabase\test\run_final075_local_auth_stub.sql'
$seed = Join-Path $Root 'supabase\test\run_final075_singleton_seed.sql'
# grant_align is hosted-only (new-project auto GRANT). Local dump already has verify ACLs.

& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$Target' AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Target;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Target;"

$Turi = "postgresql://postgres:postgres@127.0.0.1:54322/$Target"
& $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS pgcrypto;"
if ($LASTEXITCODE -ne 0) { throw 'pgcrypto failed' }
& $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $stub
if ($LASTEXITCODE -ne 0) { throw 'auth stub failed' }

# Roles exist on this cluster (Supabase local). GRANT in dump needs them.
& $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $schema
if ($LASTEXITCODE -ne 0) { throw 'schema apply failed' }

& $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $seed
if ($LASTEXITCODE -ne 0) { throw 'seed failed' }

$snap = Join-Path $Root 'supabase\test\run_final075_catalog_snapshot.sql'
Write-Host '--- verify snapshot ---'
& $Psql "postgresql://postgres:postgres@127.0.0.1:54322/$Verify" -P pager=off -f $snap
Write-Host '--- rehearsal snapshot ---'
& $Psql $Turi -P pager=off -f $snap

Write-Host '--- catalog compare (structure) ---'
& powershell -NoProfile -File "$PSScriptRoot\final075-catalog-compare.ps1" -LeftDb $Verify -RightDb $Target
$cmp = $LASTEXITCODE

# Data emptiness on rehearsal (except singletons)
Write-Host '--- empty business data ---'
& $Psql $Turi -P pager=off -c "SELECT (SELECT COUNT(*) FROM cities) AS cities, (SELECT COUNT(*) FROM products) AS products, (SELECT COUNT(*) FROM orders) AS orders, (SELECT COUNT(*) FROM profiles) AS profiles;"

if ($cmp -ne 0) {
  Write-Host 'REHEARSAL_BLOCKED catalog mismatch (see L/R lines; grants may differ after align)'
  exit 2
}
Write-Host 'REHEARSAL_PASS'
exit 0
