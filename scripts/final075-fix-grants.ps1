# TEST-only revoke of authenticated TRUNCATE/REFERENCES/TRIGGER. No full schema apply.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'REVOKE-AUTH-TRUNCATE-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected after reviewing FINAL0741-REPORT.md."
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_fix_optional_authenticated_table_grants.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host '=== rls_auto_enable fingerprint (read-only) ==='
  Invoke-Final075Sql -ReadOnly -Sql "SELECT p.proname, p.pronargs, p.prorettype::regtype AS return_type, p.prosecdef, pg_get_userbyid(p.proowner) AS owner, coalesce(array_to_string(p.proconfig, ','), '') AS proconfig FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='rls_auto_enable';" | Out-Host
  Invoke-Final075Sql -ReadOnly -Sql "SELECT e.evtname, e.evtevent, e.evtfoid::regprocedure AS fn FROM pg_event_trigger e JOIN pg_proc p ON p.oid=e.evtfoid JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='rls_auto_enable';" | Out-Host

  Write-Host '=== applying TEST grant fix ==='
  Invoke-Final075SqlFile -Path $sql
  Write-Host 'GRANT_FIX_DONE — run scripts/final075-close-verify.ps1'
} finally {
  Clear-Final075TestEnv
}
