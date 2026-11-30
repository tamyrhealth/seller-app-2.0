# Local-only: production and hostile connection params must be refused BEFORE psql.
# Does not connect to hosted TEST or production. Does not prompt for a password.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. "$PSScriptRoot\final075-pg.ps1"
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'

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

Clear-Final075LibpqEnv

Expect-Throw 'prod pooler host' {
  $env:PGHOST = 'aws-1-ap-northeast-2.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'production|PGHOST|northeast-2|forbidden'

Clear-Final075LibpqEnv
Expect-Throw 'prod project user' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vkdoosnksmezigdrqsxx'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'production|PGUSER|forbidden|vkdoo'

Clear-Final075LibpqEnv
Expect-Throw 'PROD_DB_URI set' {
  $env:PROD_DB_URI = 'postgresql://postgres.vkdoosnksmezigdrqsxx@aws-1-ap-northeast-2.pooler.supabase.com:5432/postgres'
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'PROD_DB_URI|production'

Clear-Final075LibpqEnv
Expect-Throw 'PGHOSTADDR override' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGHOSTADDR = '1.2.3.4'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'PGHOSTADDR'

Clear-Final075LibpqEnv
Expect-Throw 'PGSERVICE' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  $env:PGSERVICE = 'prod'
  Assert-Final075PinnedConnection
} 'PGSERVICE'

Clear-Final075LibpqEnv
Expect-Throw 'wrong port' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '6543'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'PGPORT'

Clear-Final075LibpqEnv
Expect-Throw 'wrong database' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
  $env:PGDATABASE = 'seller'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'PGDATABASE'

Clear-Final075LibpqEnv
Expect-Throw 'unqualified postgres user is not TEST pin' {
  $env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
  $env:PGPORT = '5432'
  $env:PGUSER = 'postgres'
  $env:PGDATABASE = 'postgres'
  $env:PGSSLMODE = 'require'
  Assert-Final075PinnedConnection
} 'PGUSER'

Clear-Final075LibpqEnv
$env:PGHOST = 'aws-1-ap-northeast-1.pooler.supabase.com'
$env:PGPORT = '5432'
$env:PGUSER = 'postgres.vgfsbmmcsphmuweklvby'
$env:PGDATABASE = 'postgres'
$env:PGSSLMODE = 'require'
Expect-Ok 'pinned TEST env' { Assert-Final075PinnedConnection }
$connectArgs = Get-Final075PsqlConnectArgs
Expect-Ok 'connect args host' {
  if ($connectArgs -notcontains 'aws-1-ap-northeast-1.pooler.supabase.com') { throw 'missing TEST host' }
  if ($connectArgs -notcontains 'postgres.vgfsbmmcsphmuweklvby') { throw 'missing TEST user' }
  if ($connectArgs -contains 'vkdoosnksmezigdrqsxx') { throw 'prod ref in args' }
  if ($connectArgs -contains 'aws-1-ap-northeast-2.pooler.supabase.com') { throw 'prod pooler in args' }
}

$sql = Get-Content -LiteralPath (Join-Path $Root 'supabase\test\run_final075_preflight.sql') -Raw
Expect-Ok 'preflight SQL does not require current_user test ref' {
  if ($sql -match 'expected postgres\.vgfsbmmcsphmuweklvby') { throw 'old current_user TEST guard still present' }
  if ($sql -notmatch 'current_user is NOT project identity') { throw 'missing identity comment' }
  if ($sql -notmatch 'production maintenance lock table') { throw 'missing prod lock refuse' }
  if ($sql -match 'Refuse: production project ref in pg_settings') { throw 'pg_settings substring must not be fatal identity' }
  if ($sql -match 'vkdoosnksmezigdrqsxx') { throw 'preflight SQL must not contain contiguous production ref' }
}

Expect-Ok 'fp event_trigger|secdef' {
  if (-not (Test-Final075RlsAutoEnableFingerprint 'event_trigger|secdef')) { throw 'canonical fingerprint rejected' }
}
Expect-Ok 'fp rejects t/true/invoker/multiline' {
  foreach ($bad in @('event_trigger|t', 'event_trigger|true', 'event_trigger|invoker', 'event_trigger|secdef`nextra', 'event_trigger|secdef ', 'foo|secdef', '')) {
    if (Test-Final075RlsAutoEnableFingerprint $bad) { throw "weak fingerprint accepted: $bad" }
  }
}
Expect-Ok 'scalar single 6' {
  $v = Convert-Final075SingleInteger -Raw '6' -Label 't'
  if ($v -ne 6) { throw "v=$v" }
}
Expect-Throw 'scalar two rows' { Convert-Final075SingleInteger -Raw @('6', '7') -Label 't' } 'expected exactly 1'
Expect-Throw 'scalar notice plus int' { Convert-Final075SingleInteger -Raw @('NOTICE: hi', '6') -Label 't' } 'expected exactly 1'
Expect-Throw 'scalar at-wrap last-1 still array of digits and junk' { Convert-Final075SingleInteger -Raw @('SET foo', '6') -Label 't' } 'expected exactly 1'
Expect-Ok 'local psql scalar COUNT' {
  Clear-Final075LibpqEnv
  $raw = & $Psql 'postgresql://postgres:postgres@127.0.0.1:54322/seller_app_final073b2_verify?sslmode=disable' -P pager=off -q -t -A -c 'SELECT 6'
  if ($LASTEXITCODE -ne 0) { throw "psql exit=$LASTEXITCODE" }
  $v = Convert-Final075SingleInteger -Raw $raw -Label 'local6'
  if ($v -ne 6) { throw "local v=$v raw=$raw" }
}

# Server SQL: unqualified postgres must not fail the identity DO (local cluster).
# Wipe libpq pin first so PGSSLMODE=require cannot hijack 127.0.0.1.
Clear-Final075LibpqEnv
$Uri = 'postgresql://postgres:postgres@127.0.0.1:54322/seller_app_final075_schema?sslmode=disable'
$ident = @'
DO $$
DECLARE
  v_user text := current_user::text;
BEGIN
  IF v_user LIKE '%vkdoosnksmezigdrqsxx%' THEN
    RAISE EXCEPTION 'Refuse: production project ref in session identity';
  END IF;
  IF v_user NOT IN ('postgres', 'supabase_admin') THEN
    RAISE EXCEPTION 'Refuse: unexpected current_user %', v_user;
  END IF;
END $$;
'@
$identOut = & $Psql $Uri -P pager=off --set ON_ERROR_STOP=1 -c $ident
if ($LASTEXITCODE -ne 0) {
  Write-Host 'FAIL local identity DO on postgres role'
  $script:Fails++
} else {
  Write-Host 'PASS local identity DO allows current_user=postgres'
}

Clear-Final075LibpqEnv
Write-Host "fails=$script:Fails"
if ($script:Fails -ne 0) { exit 2 }
Write-Host 'GUARD_SELFTEST_PASS'
exit 0
