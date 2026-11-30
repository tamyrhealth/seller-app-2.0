# Read-only close-verify. Default: local etalon vs hosted TEST pin.
# -TargetUri: local fixture URI (no hosted connection).
param(
  [string]$TargetUri = ''
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-pg.ps1"
$Psql = Get-Final075Psql
$EtalonUri = 'postgresql://postgres:postgres@127.0.0.1:54322/seller_app_final073b2_verify?sslmode=disable'
$UseHosted = [string]::IsNullOrWhiteSpace($TargetUri)
$fnSql = @"
SELECT p.proname || '/' || p.pronargs::text
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
ORDER BY 1;
"@
$fpSql = @"
SELECT 'event_trigger' || '|' || CASE WHEN p.prosecdef THEN 'secdef' ELSE 'invoker' END
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public'
  AND p.proname='rls_auto_enable'
  AND p.pronargs=0
  AND p.prorettype = 'event_trigger'::regtype
"@

function Get-TargetTuples([string]$Sql, [string]$Label) {
  if ($UseHosted) {
    return Invoke-Final075Sql -ReadOnly -TuplesOnly -Sql $Sql
  }
  return Invoke-Final075LocalTuples -Uri $TargetUri -Sql $Sql -Label $Label
}

function Get-TargetCount([string]$Sql, [string]$Label) {
  return (Convert-Final075SingleInteger -Raw (Get-TargetTuples $Sql $Label) -Label $Label)
}

Write-Host '=== etalon function list ==='
$etalonRaw = Invoke-Final075LocalTuples -Uri $EtalonUri -Sql $fnSql -Label 'etalon_fns'
$etalonPack = Get-Final075PsqlRowPack -Raw $etalonRaw -Label 'etalon_fns'
Assert-Final075FnKeyRows -Pack $etalonPack
Write-Host "etalon_fns=$($etalonPack.RowCount)"

if ($UseHosted) {
  Set-Final075TestEnv
}
$blocked = $false
try {
  if ($UseHosted) { Assert-Final075TestTarget }
  $Root = Split-Path $PSScriptRoot -Parent
  if ($UseHosted) {
    Write-Host '=== hosted close-verify SQL ==='
    Invoke-Final075SqlFile -Path (Join-Path $Root 'supabase\test\run_final075_close_verify.sql') -ReadOnly
  } else {
    Write-Host "=== local target $TargetUri ==="
    & $Psql $TargetUri -P pager=off --set ON_ERROR_STOP=1 -f (Join-Path $Root 'supabase\test\run_final075_close_verify.sql')
    if ($LASTEXITCODE -ne 0) { throw "target close-verify SQL psql exit=$LASTEXITCODE" }
  }

  Write-Host '=== function name diff ==='
  $targetRaw = Get-TargetTuples $fnSql 'hosted_fns'
  $targetPack = Get-Final075PsqlRowPack -Raw $targetRaw -Label 'hosted_fns'
  Assert-Final075FnKeyRows -Pack $targetPack
  Write-Host "hosted_fns=$($targetPack.RowCount)"

  $fpLine = ''
  try {
    $fpLine = Convert-Final075SingleText -Raw (Get-TargetTuples $fpSql 'rls_auto_enable fingerprint') -Label 'rls_auto_enable fingerprint'
  } catch {
    Write-Host "CLOSE_VERIFY_BLOCKED $($_.Exception.Message)"
    $blocked = $true
  }
  $evtN = Get-TargetCount "SELECT COUNT(*) FROM pg_event_trigger e JOIN pg_proc p ON p.oid=e.evtfoid JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='rls_auto_enable' AND e.evtevent='ddl_command_end'" 'rls_auto_enable event triggers'
  $trunc = Get-TargetCount "SELECT COUNT(*) FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRUNCATE'" 'authenticated_truncate'
  $refs = Get-TargetCount "SELECT COUNT(*) FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='REFERENCES'" 'authenticated_references'
  $trg = Get-TargetCount "SELECT COUNT(*) FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRIGGER'" 'authenticated_trigger'
  $sel = Get-TargetCount "SELECT COUNT(*) FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='SELECT'" 'authenticated_select'
  $anon = Get-TargetCount "SELECT COUNT(*) FROM information_schema.table_privileges WHERE table_schema='public' AND grantee='anon'" 'anon_table_privs'
  $exec = Get-TargetCount "SELECT COUNT(*) FROM information_schema.routine_privileges WHERE specific_schema='public' AND grantee='authenticated' AND privilege_type='EXECUTE'" 'exec_authenticated'

  $result = Complete-Final075CloseVerify -EtalonPack $etalonPack -TargetPack $targetPack -Fingerprint $fpLine -EventTriggerCount $evtN -Trunc $trunc -Refs $refs -Trg $trg -Sel $sel -Anon $anon -Exec $exec
  Write-Host "only_etalon=$($result.OnlyEtalon.Count) only_hosted=$($result.OnlyTarget.Count)"
  $result.OnlyEtalon | ForEach-Object { Write-Host "ETALON $_" }
  $result.OnlyTarget | ForEach-Object { Write-Host "HOSTED $_" }
  Write-Host "authenticated SELECT=$sel TRUNCATE=$trunc REFERENCES=$refs TRIGGER=$trg anon=$anon exec=$exec fingerprint=$fpLine evt=$evtN"
  foreach ($r in $result.Reasons) {
    Write-Host "CLOSE_VERIFY_BLOCKED $r"
    $blocked = $true
  }
  if ($blocked -or -not $result.Pass) {
    Write-Host 'CLOSE_VERIFY_BLOCKED'
    exit 2
  }
  Write-Host 'CLOSE_VERIFY_PASS'
  exit 0
} finally {
  if ($UseHosted) { Clear-Final075TestEnv }
}
