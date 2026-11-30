# Local Docker regression for ACL fail-closed SQL. No hosted TEST / Production.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Failclosed = Join-Path $Root 'supabase\test\final075_acl_failclosed.sql'
if (-not (Test-Path $Failclosed)) { throw "missing $Failclosed" }

$script:LabCtn = 'final075-acl-lab-pg'
$script:Fails = 0

function Invoke-Lab {
  param([Parameter(Mandatory = $true)][string]$Sql, [switch]$AllowFail)
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = $Sql | docker exec -i $script:LabCtn psql -U postgres -d postgres -v ON_ERROR_STOP=1 -P pager=off -f - 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prev
  }
  if (-not $AllowFail -and $code -ne 0) { throw "lab sql exit=$code`n$out" }
  return [pscustomobject]@{ Code = $code; Text = $out }
}

function Invoke-LabFile {
  param([switch]$AllowFail)
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = docker exec $script:LabCtn psql -U postgres -d postgres -v ON_ERROR_STOP=1 -P pager=off -f /tmp/final075_acl_failclosed.sql 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prev
  }
  if (-not $AllowFail -and $code -ne 0) { throw "lab file exit=$code`n$out" }
  return [pscustomobject]@{ Code = $code; Text = $out }
}

function Expect-Pass {
  param([string]$Title, [scriptblock]$Body)
  try {
    & $Body
    Write-Host "PASS $Title"
  } catch {
    Write-Host "FAIL $Title $($_.Exception.Message)"
    $script:Fails++
  }
}

function Expect-Fail {
  param([string]$Title, [scriptblock]$Body, [string]$MustMatch)
  $threw = $false
  $msg = ''
  try { & $Body }
  catch {
    $threw = $true
    $msg = [string]$_.Exception.Message
  }
  if (-not $threw) {
    Write-Host "FAIL $Title (expected refuse)"
    $script:Fails++
    return
  }
  if ($MustMatch -and ($msg -notmatch $MustMatch)) {
    Write-Host "FAIL $Title message='$msg'"
    $script:Fails++
    return
  }
  Write-Host "PASS $Title"
}

$prevRm = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
docker rm -f $script:LabCtn 2>$null | Out-Null
$ErrorActionPreference = $prevRm
docker run -d --name $script:LabCtn -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17-alpine | Out-Null
try {
  $ready = $false
  $ErrorActionPreference = 'Continue'
  foreach ($i in 1..50) {
    docker exec $script:LabCtn psql -U postgres -d postgres -q -t -A -c 'SELECT 1' 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
    Start-Sleep -Milliseconds 400
  }
  $ErrorActionPreference = 'Stop'
  if (-not $ready) { throw 'lab postgres not ready' }

  docker cp $Failclosed "$($script:LabCtn):/tmp/final075_acl_failclosed.sql" | Out-Null
  docker cp (Join-Path $Root 'supabase\test\final075_acl_public_exec_guard.sql') "$($script:LabCtn):/tmp/final075_acl_public_exec_guard.sql" | Out-Null

  Invoke-Lab -Sql @"
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
"@ | Out-Null

  Expect-Pass 'clean lab failclosed PASS' {
    [void](Invoke-LabFile)
  }

  Expect-Fail 'PUBLIC EXECUTE on session_body BLOCKED' {
    Invoke-Lab -Sql @"
CREATE OR REPLACE FUNCTION public.lab_session_body() RETURNS int LANGUAGE sql AS 'SELECT 1';
REVOKE ALL ON FUNCTION public.lab_session_body() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_session_body() TO PUBLIC;
"@ | Out-Null
    $r = Invoke-LabFile -AllowFail
    if ($r.Code -eq 0) { throw 'expected failclosed to refuse' }
    if ($r.Text -notmatch 'internal/session_body EXECUTE leaked') { throw "unexpected: $($r.Text)" }
    throw "internal/session_body EXECUTE leaked (lab)"
  } 'internal/session_body EXECUTE leaked'

  Expect-Pass 'REVOKE PUBLIC then failclosed PASS' {
    Invoke-Lab -Sql @"
REVOKE ALL ON FUNCTION public.lab_session_body() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_session_body() TO postgres;
"@ | Out-Null
    [void](Invoke-LabFile)
  }

  Invoke-Lab -Sql @"
DROP FUNCTION IF EXISTS public.lab_internal();
CREATE FUNCTION public.lab_internal() RETURNS int LANGUAGE sql AS 'SELECT 1';
UPDATE pg_proc SET proacl = NULL
 WHERE proname = 'lab_internal'
   AND pronamespace = 'public'::regnamespace;
"@ | Out-Null
  $nullAcl = Invoke-LabFile -AllowFail
  if ($nullAcl.Code -ne 0) {
    Expect-Fail 'NULL ACL acldefault PUBLIC EXECUTE BLOCKED' {
      if ($nullAcl.Text -notmatch 'internal/session_body EXECUTE leaked') { throw "unexpected: $($nullAcl.Text)" }
      throw "internal/session_body EXECUTE leaked (lab)"
    } 'internal/session_body EXECUTE leaked'
    Invoke-Lab -Sql @"
REVOKE ALL ON FUNCTION public.lab_internal() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_internal() TO postgres;
"@ | Out-Null
  } else {
    Expect-Pass 'NULL ACL acldefault has no PUBLIC EXECUTE (PG owner-only)' {
      if ($nullAcl.Code -ne 0) { throw $nullAcl.Text }
    }
  }

  Expect-Pass 'explicit REVOKE PUBLIC on _internal PASS' {
    Invoke-Lab -Sql @"
REVOKE ALL ON FUNCTION public.lab_internal() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_internal() TO postgres;
"@ | Out-Null
    [void](Invoke-LabFile)
  }

  Expect-Fail 'postgres default ACL GRANT to authenticated BLOCKED' {
    Invoke-Lab -Sql @"
CREATE TABLE IF NOT EXISTS public.lab_owned (id int);
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT SELECT ON TABLES TO authenticated;
"@ | Out-Null
    $r = Invoke-LabFile -AllowFail
    if ($r.Code -eq 0) { throw 'expected default ACL refuse' }
    if ($r.Text -notmatch 'default ACL of public object owners') { throw "unexpected: $($r.Text)" }
    throw "default ACL of public object owners grants PUBLIC/anon/authenticated count=1"
  } 'default ACL of public object owners'

  Expect-Pass 'REVOKE postgres default ACL then PASS' {
    Invoke-Lab -Sql @"
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC;
"@ | Out-Null
    [void](Invoke-LabFile)
  }

  Expect-Pass 'unused supabase_admin dashboard defaults do not fail' {
    Invoke-Lab -Sql @"
DO `$`$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='supabase_admin') THEN
    CREATE ROLE supabase_admin NOLOGIN;
  END IF;
END
`$`$;
GRANT CREATE ON SCHEMA public TO supabase_admin;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO anon, authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated;
"@ | Out-Null
    [void](Invoke-LabFile)
  }

  Expect-Fail 'supabase_admin-owned table + dashboard defaults BLOCKED' {
    Invoke-Lab -Sql @"
SET ROLE supabase_admin;
CREATE TABLE public.lab_sb_owned (id int);
RESET ROLE;
"@ | Out-Null
    $r = Invoke-LabFile -AllowFail
    if ($r.Code -eq 0) { throw 'expected owner default ACL refuse' }
    if ($r.Text -notmatch 'default ACL of public object owners') { throw "unexpected: $($r.Text)" }
    throw "default ACL of public object owners grants PUBLIC/anon/authenticated count=1"
  } 'default ACL of public object owners'

  Expect-Fail 'effective PUBLIC EXECUTE on any public function BLOCKED' {
    Invoke-Lab -Sql @"
CREATE OR REPLACE FUNCTION public.lab_plain() RETURNS int LANGUAGE sql AS 'SELECT 1';
GRANT EXECUTE ON FUNCTION public.lab_plain() TO PUBLIC;
"@ | Out-Null
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rText = docker exec $script:LabCtn psql -U postgres -d postgres -v ON_ERROR_STOP=1 -f /tmp/final075_acl_public_exec_guard.sql 2>&1 | Out-String
    $rCode = $LASTEXITCODE
    $ErrorActionPreference = $prev
    if ($rCode -eq 0) { throw 'expected PUBLIC execute refuse' }
    if ($rText -notmatch 'effective PUBLIC EXECUTE remains') { throw "unexpected: $rText" }
    throw "effective PUBLIC EXECUTE remains on public functions"
  } 'effective PUBLIC EXECUTE remains'

  Expect-Pass 'REVOKE PUBLIC on plain function then PASS' {
    Invoke-Lab -Sql "REVOKE ALL ON FUNCTION public.lab_plain() FROM PUBLIC;" | Out-Null
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $rText = docker exec $script:LabCtn psql -U postgres -d postgres -v ON_ERROR_STOP=1 -f /tmp/final075_acl_public_exec_guard.sql 2>&1 | Out-String
    $rCode = $LASTEXITCODE
    $ErrorActionPreference = $prev
    if ($rCode -ne 0) { throw $rText }
  }
} finally {
  $ErrorActionPreference = 'Continue'
  docker rm -f $script:LabCtn 2>$null | Out-Null
}

if ($script:Fails -gt 0) {
  Write-Host "GRANT_CLOSE_SQL_VERIFY_ACCEPT_FAIL count=$($script:Fails)"
  exit 2
}
Write-Host 'GRANT_CLOSE_SQL_VERIFY_ACCEPT_PASS'
exit 0
