# TEST-only apply of authenticated GRANT patch. Hidden database password.
param(
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'GRANT-APP-TABLE-PATCH-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$snap = Join-Path $Root 'supabase\test\run_final075_grant_acl_snapshot.sql'
$apply = Join-Path $Root 'supabase\test\run_final075_grant_app_table_patch.sql'
$verify = Join-Path $Root 'supabase\test\run_final075_grant_app_table_patch_verify.sql'
foreach ($p in @($snap, $apply, $verify)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

$outDir = Join-Path $Root 'supabase\test\_generated'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$snapOut = Join-Path $outDir "acl-before-grant-patch-$stamp.txt"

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

  Write-Host "=== ACL snapshot -> $snapOut ==="
  Invoke-Final075SqlFile -Path $snap -ReadOnly | Tee-Object -FilePath $snapOut | Out-Host

  Write-Host '=== applying TEST GRANT patch ==='
  Invoke-Final075SqlFile -Path $apply
  Write-Host '=== verify ==='
  Invoke-Final075SqlFile -Path $verify -ReadOnly
  Write-Host 'GRANT_APP_TABLE_PATCH_DONE'
} finally {
  Clear-Final075TestEnv
}
