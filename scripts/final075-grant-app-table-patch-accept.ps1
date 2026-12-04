# Local parser/guard tests for grant-patch preflight. No hosted TEST or Production.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. "$PSScriptRoot\final075-pg.ps1"

$script:Fails = 0
function Expect-Throw {
  param([string]$Name, [scriptblock]$Body, [string]$MustMatch)
  $threw = $false
  $msg = ''
  try { & $Body }
  catch {
    $threw = $true
    $msg = [string]$_.Exception.Message
  }
  if (-not $threw) {
    Write-Host "FAIL $Name (expected refuse)"
    $script:Fails++
    return
  }
  if ($MustMatch -and ($msg -notmatch $MustMatch)) {
    Write-Host "FAIL $Name message='$msg'"
    $script:Fails++
    return
  }
  Write-Host "PASS $Name"
}

function Expect-Ok {
  param([string]$Name, [scriptblock]$Body)
  try {
    & $Body
    Write-Host "PASS $Name"
  } catch {
    Write-Host "FAIL $Name $($_.Exception.Message)"
    $script:Fails++
  }
}

Expect-Ok 'nolock PASS' {
  $p = Assert-Final075GrantPatchPreflight -Raw "postgres|absent|true|7"
  if ($p.MaintenanceLock -ne 'absent') { throw 'lock field not absent' }
  if ($p.ProfilesSelect -ne 'true') { throw 'profiles_select not true' }
  if ($p.AuthenticatedSelect -ne 7) { throw 'select count' }
}

Expect-Ok 'nolock ignores substring LOCK in other fields' {
  [void](Assert-Final075GrantPatchPreflight -Raw "postgres|absent|true|7")
}

Expect-Throw 'lock BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|present|true|7'
} 'maintenance lock table present'

Expect-Throw 'legacy nolock token BLOCKED as unknown' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|nolock|true|7'
} 'lock field unknown'

Expect-Throw 'unknown lock BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|maybe|true|7'
} 'lock field unknown'

Expect-Throw 'unknown profiles_select BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|absent|t|7'
} 'profiles_select field unknown'

Expect-Throw 'profiles false BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|absent|false|7'
} 'authenticated SELECT on profiles is false'

Expect-Throw 'format too few fields BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|absent|true'
} 'format invalid'

Expect-Throw 'format extra fields BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|absent|true|7|extra'
} 'format invalid'

Expect-Throw 'format non-integer count BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw 'postgres|absent|true|seven'
} 'format invalid'

Expect-Throw 'empty BLOCKED' {
  Assert-Final075GrantPatchPreflight -Raw '   '
} 'preflight empty'

Expect-Throw 'tariff upsert script refuses wrong Confirm' {
  & (Join-Path $PSScriptRoot 'final075-grant-tariff-plan-upsert.ps1') -Confirm 'WRONG'
} 'Refuse'

Expect-Ok 'tariff upsert script pins TEST Confirm token and SQL files' {
  $src = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'final075-grant-tariff-plan-upsert.ps1') -Raw
  if ($src -notmatch 'GRANT-TARIFF-PLAN-UPSERT-VGFSBMMCSPHMUWEKLVBY') { throw 'missing Confirm token' }
  if ($src -notmatch 'run_final075_grant_tariff_plan_upsert.sql') { throw 'missing apply sql' }
  if ($src -notmatch 'run_final075_grant_close_sql_verify.sql') { throw 'missing close verify' }
  if ($src -match '(?i)GRANT ALL ON') { throw 'script must not GRANT ALL' }
  $sql = Get-Content -LiteralPath (Join-Path $Root 'supabase\test\run_final075_grant_tariff_plan_upsert.sql') -Raw
  if ($sql -match '(?i)GRANT ALL ON') { throw 'SQL must not GRANT ALL' }
  if ($sql -notmatch 'assert_active_auth_session') { throw 'SQL must require session wrap' }
  if ($sql -notmatch 'seller_commission_require_active_admin') { throw 'SQL must require admin gate' }
}

Expect-Ok 'no substring LOCK match in apply script' {
  $src = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'final075-grant-app-table-patch.ps1') -Raw
  if ($src -match "(?i)-match\s+'LOCK'") { throw 'apply script still substring-matches LOCK' }
  if ($src -match "(?i)-notmatch\s+'\\\|t\\\|'") { throw 'apply script still substring-matches |t|' }
  if ($src -notmatch 'Assert-Final075GrantPatchPreflight') { throw 'apply script missing strict preflight parser' }
  if ($src -notmatch "THEN 'present' ELSE 'absent'") { throw 'SQL lock tokens must be present/absent' }
}

Clear-Final075LibpqEnv
Expect-Throw 'production connection BLOCKED' {
  $env:PGHOST = 'aws-1-ap-northeast-2.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'Refuse'

Expect-Throw 'production ref user BLOCKED' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vkdoosnksmezigdrqsxx'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'Refuse'

Clear-Final075LibpqEnv

if ($script:Fails -gt 0) {
  Write-Host "GRANT_PATCH_PREFLIGHT_ACCEPT_FAIL count=$($script:Fails)"
  exit 2
}
Write-Host 'GRANT_PATCH_PREFLIGHT_ACCEPT_PASS'
exit 0
