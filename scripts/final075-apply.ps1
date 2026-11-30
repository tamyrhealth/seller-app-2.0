# Apply public schema to hosted TEST. Explicit owner confirmation required.
# Does not use .env.local, PROD_DB_URI, or production ref.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'APPLY-TEST-SCHEMA-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected after read-only preflight PASS and owner approval."
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$schema = Join-Path $Root 'supabase\test\_generated\public_schema.sql'
$seed = Join-Path $Root 'supabase\test\run_final075_singleton_seed.sql'
$grant = Join-Path $Root 'supabase\test\run_final075_grant_align.sql'
if (-not (Test-Path $schema)) {
  throw 'Missing schema dump. Run scripts/final075-prepare-schema-dump.ps1 and local rehearsal first.'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host 'Gate: refuse if application tables already exist.'
  $gate = Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql "SELECT COUNT(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r' AND c.relname IN ('orders','profiles','wac_system_state');"
  $n = Convert-Final075SingleInteger -Raw $gate -Label 'apply_gate_app_tables'
  if ($n -gt 0) {
    throw "Refuse: public already has $n application tables. Will not overwrite hosted test."
  }

  Write-Host 'Applying public schema (hosted Auth/Storage untouched).'
  Invoke-Final075SqlFile -Path $schema
  Invoke-Final075SqlFile -Path $seed
  Invoke-Final075SqlFile -Path $grant
  Write-Host 'APPLY_DONE — run scripts/final075-verify.ps1'
} finally {
  Clear-Final075TestEnv
}
