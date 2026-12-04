# Local rounding selftest for W5 COGS verifier. Refuses hosted TEST/PROD refs.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'W5-COGS-SELFTEST-LOCAL') {
  throw 'Refuse: pass -Confirm W5-COGS-SELFTEST-LOCAL'
}

$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql)) { throw "psql not found: $Psql" }
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_w5_cogs_rounding_selftest.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }

$uri = $env:LOCAL_PG_URI
if ([string]::IsNullOrWhiteSpace($uri)) {
  $uri = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
}
if ($uri -match 'vgfsbmmcsphmuweklvby' -or $uri -match 'vkdoosnksmezigdrqsxx' -or $uri -match 'pooler.supabase.com') {
  throw 'Refuse: LOCAL_PG_URI points at hosted Supabase'
}

Write-Host '=== W5 COGS ROUNDING SELFTEST (local) ==='
& $Psql $uri -P pager=off --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -f $sql
if ($LASTEXITCODE -ne 0) { throw "selftest exit=$LASTEXITCODE" }
Write-Host 'W5_COGS_ROUNDING_SELFTEST_PASS'
