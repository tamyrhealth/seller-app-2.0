# Local acceptance of FINAL-07.4.2 profile bootstrap. Isolated DB only. No hosted TEST/production.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-pg.ps1"
. "$PSScriptRoot\final075-seed-auth-lib.ps1"

$Psql = Get-Final075Psql
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres?sslmode=disable'
$TemplateDb = 'seller_app_final075_schema'
$Target = 'seller_app_final075_seed'
$Forbidden = @('seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup', 'postgres', 'seller_app_final073b2_verify')
if ($Target -in $Forbidden) { throw 'Refuse target' }

$AdminId = 'b2b6ba7b-212b-4bfe-841d-60d32020f574'
$MgrId = '1005e3a4-70dd-4169-ba17-71dc75ec6bbb'
$ExtraId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
$Root = Split-Path $PSScriptRoot -Parent
$JwtStub = Join-Path $Root 'supabase\test\run_final075_hosted_auth_jwt_stub.sql'
$Uri = "postgresql://postgres:postgres@127.0.0.1:54322/${Target}?sslmode=disable"
$script:Fails = 0

function Invoke-Admin([string]$Sql) {
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { throw "admin sql failed" }
}

function Invoke-T([string]$Sql) {
  $out = & $Psql $Uri -P pager=off --set ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { throw "target sql failed" }
  return $out
}

function Invoke-TScalar([string]$Sql) {
  $out = & $Psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { throw "target scalar sql failed" }
  return ([string](@($out) | Where-Object { $_ -ne $null } | Select-Object -Last 1)).Trim()
}

function Expect-NoticeOrError([string]$Name, [string]$Sql, [string]$Needle) {
  $tmp = Join-Path $env:TEMP ("final075-seed-accept-" + [guid]::NewGuid().ToString('N') + '.sql')
  Set-Content -LiteralPath $tmp -Value $Sql -Encoding UTF8
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $Psql $Uri -P pager=off --set ON_ERROR_STOP=0 -f $tmp 2>&1 | ForEach-Object { $_.ToString() } | Out-String
  } finally {
    $ErrorActionPreference = $prev
    Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
  }
  if ($out -notmatch [regex]::Escape($Needle) -and $out -notlike "*$Needle*") {
    Write-Host "FAIL $Name"
    $script:Fails++
  } else {
    Write-Host "PASS $Name"
  }
}

Write-Host '=== FINAL-07.4.2 local seed acceptance ==='
Invoke-Admin "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$Target' AND pid <> pg_backend_pid();"
Invoke-Admin "DROP DATABASE IF EXISTS $Target;"
Invoke-Admin "CREATE DATABASE $Target TEMPLATE $TemplateDb;"
& $Psql $Uri -P pager=off --set ON_ERROR_STOP=1 -f $JwtStub
if ($LASTEXITCODE -ne 0) { throw 'jwt stub failed' }

Invoke-T @"
INSERT INTO auth.users (id) VALUES ('$AdminId'::uuid), ('$MgrId'::uuid), ('$ExtraId'::uuid)
ON CONFLICT DO NOTHING;
"@ | Out-Null

# Partial Auth seed: users exist, profiles empty.
$empty = Invoke-TScalar "SELECT COUNT(*)::text FROM public.profiles;"
if ($empty -ne '0') { throw "fixture profiles not empty (count=$empty)" }

Write-Host '--- pooler INSERT admin without replica must fail ---'
Expect-NoticeOrError 'pooler-insert-admin-blocked' @"
DO `$`$
BEGIN
  INSERT INTO public.profiles (id, role, display_name, is_active)
  VALUES ('$AdminId'::uuid, 'admin', 'TEST Admin', true);
END `$`$;
"@ 'Not allowed to change role'

Write-Host '--- JWT service_role INSERT admin without replica must fail ---'
Expect-NoticeOrError 'jwt-service-insert-admin-blocked' @"
SELECT set_config('request.jwt.claim.role', 'service_role', true);
SELECT set_config('request.jwt.claims', json_build_object('role','service_role','iss','supabase')::text, true);
INSERT INTO public.profiles (id, role, display_name, is_active)
VALUES ('$AdminId'::uuid, 'admin', 'TEST Admin', true);
"@ 'Not allowed to change role'

$rows = @(
  @{ id = $AdminId; role = 'admin'; name = 'TEST Admin' },
  @{ id = $MgrId; role = 'manager'; name = 'TEST Manager' }
)
$sql1 = Get-Final075ProfileBootstrapSql -Rows $rows
Write-Host '--- bootstrap first run (0 profiles) ---'
Invoke-T $sql1 | Out-Null
$countsText = Invoke-TScalar "SELECT string_agg(role || '=' || cnt::text, ',' ORDER BY role) FROM (SELECT role, COUNT(*) AS cnt FROM public.profiles GROUP BY 1) s;"
if ($countsText -notmatch 'admin=1' -or $countsText -notmatch 'manager=1') {
  Write-Host "FAIL first bootstrap counts $countsText"; $script:Fails++
} else { Write-Host 'PASS first bootstrap admin=1 manager=1' }

Write-Host '--- bootstrap second run (idempotent) ---'
Invoke-T $sql1 | Out-Null
$nLast = Invoke-TScalar "SELECT COUNT(*)::text FROM public.profiles;"
if ($nLast -ne '2') { Write-Host "FAIL rerun count=$nLast"; $script:Fails++ } else { Write-Host 'PASS rerun still 2 profiles' }

Write-Host '--- privilege escalation still blocked ---'
Expect-NoticeOrError 'seller-cannot-become-admin' @"
DO `$`$
BEGIN
  EXECUTE 'SET LOCAL session_replication_role = replica';
  INSERT INTO public.profiles (id, role, display_name, is_active)
  VALUES ('$ExtraId'::uuid, 'seller', 'TEST Seller', true)
  ON CONFLICT (id) DO NOTHING;
END `$`$;
RESET session_replication_role;
UPDATE public.profiles SET role = 'admin' WHERE id = '$ExtraId'::uuid;
"@ 'Not allowed to change role'

Expect-NoticeOrError 'jwt-service-cannot-insert-third-admin' @"
SELECT set_config('request.jwt.claim.role', 'service_role', true);
INSERT INTO public.profiles (id, role, display_name, is_active)
VALUES ('$ExtraId'::uuid, 'admin', 'evil', true);
"@ 'Not allowed to change role'

$sellerRole = Invoke-TScalar "SELECT role::text FROM public.profiles WHERE id = '$ExtraId'::uuid;"
if ($sellerRole -ne 'seller') { Write-Host "FAIL extra profile role=$sellerRole"; $script:Fails++ } else { Write-Host 'PASS extra profile remains seller' }

$bizLast = Invoke-TScalar "SELECT (SELECT COUNT(*) FROM cities)::text || ',' || (SELECT COUNT(*) FROM products)::text || ',' || (SELECT COUNT(*) FROM orders)::text;"
if ($bizLast -ne '0,0,0') { Write-Host "FAIL business counts $bizLast"; $script:Fails++ } else { Write-Host 'PASS cities/products/orders=0' }

$trgLast = Invoke-TScalar "SELECT string_agg(tgname, ',' ORDER BY tgname) FROM pg_trigger WHERE tgrelid='public.profiles'::regclass AND NOT tgisinternal;"
if ($trgLast -notmatch 'auth_session_guard_profiles' -or $trgLast -notmatch 'profiles_prevent_privilege_escalation') {
  Write-Host "FAIL triggers $trgLast"; $script:Fails++
} else { Write-Host 'PASS profiles triggers still installed' }

Invoke-T "DELETE FROM public.profiles WHERE id = '$ExtraId'::uuid;" | Out-Null
$staffLast = Invoke-TScalar "SELECT COUNT(*) FILTER (WHERE role='admin')::text || ',' || COUNT(*) FILTER (WHERE role='manager')::text || ',' || COUNT(*) FILTER (WHERE role='seller')::text FROM public.profiles;"
if ($staffLast -ne '1,1,0') { Write-Host "FAIL staff $staffLast"; $script:Fails++ } else { Write-Host 'PASS hosted-like staff 1,1,0' }

if ($script:Fails -ne 0) {
  Write-Host "SEED_AUTH_ACCEPT_FAIL fails=$($script:Fails)"
  exit 2
}
Write-Host 'SEED_AUTH_ACCEPT_PASS'
exit 0
