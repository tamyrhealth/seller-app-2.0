# Local acceptance of close-verify parser + PASS/BLOCKED matrix. No hosted TEST writes.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-pg.ps1"
$Psql = Get-Final075Psql
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres?sslmode=disable'
$EtalonUri = 'postgresql://postgres:postgres@127.0.0.1:54322/seller_app_final073b2_verify?sslmode=disable'
$TemplateDb = 'seller_app_final075_schema'
$FixDb = 'seller_app_final075_cv_fix'
$NegDb = 'seller_app_final075_cv_neg'
$FixUri = "postgresql://postgres:postgres@127.0.0.1:54322/${FixDb}?sslmode=disable"
$NegUri = "postgresql://postgres:postgres@127.0.0.1:54322/${NegDb}?sslmode=disable"
$Root = Split-Path $PSScriptRoot -Parent
$Close = Join-Path $PSScriptRoot 'final075-close-verify.ps1'
$script:Fails = 0

function Invoke-Admin([string]$Sql) {
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { throw "admin sql failed: $Sql" }
}

function Reset-Db([string]$Name) {
  Invoke-Admin "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$Name' AND pid <> pg_backend_pid();"
  Invoke-Admin "DROP DATABASE IF EXISTS $Name;"
  Invoke-Admin "CREATE DATABASE $Name TEMPLATE $TemplateDb;"
}

function Install-RlsAutoEnable([string]$Uri, [switch]$Invoker) {
  $sec = $(if ($Invoker) { 'SECURITY INVOKER' } else { 'SECURITY DEFINER' })
  $sql = @"
CREATE OR REPLACE FUNCTION public.rls_auto_enable()
RETURNS event_trigger
LANGUAGE plpgsql
$sec
SET search_path = pg_catalog
AS `$`$
BEGIN
  NULL;
END;
`$`$;
DROP EVENT TRIGGER IF EXISTS ensure_rls;
CREATE EVENT TRIGGER ensure_rls
ON ddl_command_end
WHEN TAG IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
EXECUTE FUNCTION public.rls_auto_enable();
"@
  & $Psql $Uri -P pager=off --set ON_ERROR_STOP=1 -c $sql
  if ($LASTEXITCODE -ne 0) { throw 'install rls_auto_enable failed' }
}

function Run-Close([string]$Uri) {
  $arg = "-NoProfile -File `"$Close`" -TargetUri `"$Uri`""
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Wait -PassThru -NoNewWindow
  return [int]$p.ExitCode
}

function Expect-Exit([string]$Name, [int]$Code, [int]$Want) {
  if ($Code -eq $Want) { Write-Host "PASS $Name exit=$Code" }
  else { Write-Host "FAIL $Name exit=$Code want=$Want"; $script:Fails++ }
}

Write-Host '=== parser unit: 300-line pack vs nested array ==='
$fnSql = @"
SELECT p.proname || '/' || p.pronargs::text
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
ORDER BY 1;
"@
$etalonRaw = Invoke-Final075LocalTuples -Uri $EtalonUri -Sql $fnSql -Label 'etalon_fns'
$etalonPack = Get-Final075PsqlRowPack -Raw $etalonRaw -Label 'etalon_fns'
Assert-Final075FnKeyRows -Pack $etalonPack
if ($etalonPack.RowCount -ne 300 -or $etalonPack.Rows.Length -ne 300) { Write-Host "FAIL etalon pack count=$($etalonPack.RowCount) len=$($etalonPack.Rows.Length)"; $script:Fails++ } else { Write-Host 'PASS etalon pack count=300' }

try {
  [void](Get-Final075PsqlRowPack -Raw @(,$etalonPack.Rows) -Label 'nested')
  Write-Host 'FAIL nested array was accepted'
  $script:Fails++
} catch {
  if ($_.Exception.Message -match 'nested array') { Write-Host 'PASS nested array refused' }
  else { Write-Host "FAIL nested message $($_.Exception.Message)"; $script:Fails++ }
}

try {
  [void](Convert-Final075SingleInteger -Raw @('6', '7') -Label 'two')
  Write-Host 'FAIL two-row scalar accepted'; $script:Fails++
} catch {
  if ($_.Exception.Message -match 'exactly 1') { Write-Host 'PASS two-row scalar refused' }
  else { Write-Host "FAIL two-row $($_.Exception.Message)"; $script:Fails++ }
}

Write-Host '=== positive fixture 301 fn + rls_auto_enable ==='
Reset-Db $FixDb
Install-RlsAutoEnable $FixUri
$pos = Run-Close $FixUri
Expect-Exit 'positive CLOSE_VERIFY_PASS' $pos 0

Write-Host '=== negative: missing rls_auto_enable (etalon vs schema-only) ==='
Reset-Db $NegDb
$negMissing = Run-Close $NegUri
Expect-Exit 'missing extra fn BLOCKED' $negMissing 2

Write-Host '=== negative: unknown extra function ==='
Reset-Db $NegDb
Install-RlsAutoEnable $NegUri
& $Psql $NegUri -P pager=off --set ON_ERROR_STOP=1 -c "CREATE FUNCTION public.bogus_extra_fn() RETURNS int LANGUAGE sql AS `$`$ SELECT 1 `$`$;"
if ($LASTEXITCODE -ne 0) { throw 'bogus fn failed' }
$negBogus = Run-Close $NegUri
Expect-Exit 'unknown extra fn BLOCKED' $negBogus 2

Write-Host '=== negative: wrong fingerprint (invoker) ==='
Reset-Db $NegDb
Install-RlsAutoEnable $NegUri -Invoker
$negFp = Run-Close $NegUri
Expect-Exit 'wrong fingerprint BLOCKED' $negFp 2

Write-Host '=== negative: dangerous TRUNCATE grant ==='
Reset-Db $NegDb
Install-RlsAutoEnable $NegUri
& $Psql $NegUri -P pager=off --set ON_ERROR_STOP=1 -c "GRANT TRUNCATE ON TABLE public.orders TO authenticated;"
if ($LASTEXITCODE -ne 0) { throw 'grant truncate failed' }
$negTrunc = Run-Close $NegUri
Expect-Exit 'dangerous TRUNCATE BLOCKED' $negTrunc 2

Write-Host '=== negative: unexpected stdout collapsed string ==='
$collapsed = ($etalonPack.Rows -join ' ')
try {
  $bad = Get-Final075PsqlRowPack -Raw $collapsed -Label 'collapsed'
  Assert-Final075FnKeyRows -Pack $bad
  Write-Host 'FAIL collapsed stdout accepted'; $script:Fails++
} catch {
  Write-Host 'PASS collapsed stdout refused'
}

Write-Host '=== negative: psql error ==='
try {
  [void](Invoke-Final075LocalTuples -Uri $EtalonUri -Sql 'SELECT this_function_does_not_exist();' -Label 'psql_err')
  Write-Host 'FAIL psql error did not throw'; $script:Fails++
} catch {
  if ($_.Exception.Message -match 'psql exit=') { Write-Host 'PASS psql error non-zero' }
  else { Write-Host "FAIL psql err message $($_.Exception.Message)"; $script:Fails++ }
}

Invoke-Admin "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('$FixDb','$NegDb') AND pid <> pg_backend_pid();"
Invoke-Admin "DROP DATABASE IF EXISTS $FixDb;"
Invoke-Admin "DROP DATABASE IF EXISTS $NegDb;"

Write-Host "fails=$script:Fails"
if ($script:Fails -ne 0) { exit 2 }
Write-Host 'CLOSE_VERIFY_ACCEPT_PASS'
exit 0
