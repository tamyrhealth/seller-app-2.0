# Local-only rehearsal of hosted W5 closeout SQL. Refuses hosted refs. Drops only the rehearsal DB.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'W5-CLOSEOUT-LOCAL-REHEARSE') {
  throw 'Refuse: pass -Confirm W5-CLOSEOUT-LOCAL-REHEARSE'
}

$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
if (-not (Test-Path $Psql)) { throw "psql not found: $Psql" }
$Root = Split-Path $PSScriptRoot -Parent
$Admin = 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
$Db = 'seller_app_final075_w5_closeout_rehearse'
$Forbidden = @(
  'postgres', 'seller_app_lan_ops', 'seller_app_lan_e2e', 'seller_app_lan_setup',
  'seller_app_final075_schema', 'seller_app_final075_wac_iso'
)
if ($Db -in $Forbidden) { throw 'Refuse target db' }
if ($Admin -match 'vgfsbmmcsphmuweklvby' -or $Admin -match 'vkdoosnksmezigdrqsxx' -or $Admin -match 'pooler.supabase.com') {
  throw 'Refuse: admin URI is hosted'
}

$cogs = Join-Path $Root 'supabase\test\run_final075_hosted_w5_cogs_verify.sql'
$privs = Join-Path $Root 'supabase\test\run_final075_product_cost_ledger_privs.sql'
$recon = Join-Path $Root 'supabase\test\run_final075_hosted_ops_recon.sql'
$boot = Join-Path $Root 'supabase\test\run_final075_w5_closeout_local_bootstrap.sql'
$round = Join-Path $Root 'supabase\test\run_final075_w5_cogs_rounding_selftest.sql'
$badRaise = Join-Path $Root 'supabase\test\run_final075_w5_closeout_raise_too_few.sql'
foreach ($p in @($cogs, $privs, $recon, $boot, $round, $badRaise)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}

function Test-Final075RaiseArity {
  param([string]$Path)
  $c = Get-Content -LiteralPath $Path -Raw
  $i = 0
  $bad = @()
  while ($true) {
    $slice = $c.Substring($i)
    $m = [regex]::Match($slice, "(?is)RAISE\s+(EXCEPTION|NOTICE)\s+'((?:[^']|'')*)'")
    if (-not $m.Success) { break }
    $fmt = $m.Groups[2].Value.Replace("''", "'")
    $pct = ([regex]::Matches($fmt, '(?<!%)%(?!%)')).Count
    $restStart = $i + $m.Index + $m.Length
    $rest = $c.Substring($restStart)
    $semi = $rest.IndexOf(';')
    if ($semi -lt 0) { throw "RAISE without semicolon in $Path" }
    $argsPart = $rest.Substring(0, $semi).Trim()
    if ($argsPart.StartsWith(',')) { $argsPart = $argsPart.Substring(1).Trim() }
    $argc = 0
    if ($argsPart.Length -gt 0) {
      $depth = 0
      $argc = 1
      foreach ($ch in $argsPart.ToCharArray()) {
        if ($ch -eq '(') { $depth++ }
        elseif ($ch -eq ')') { $depth-- }
        elseif ($ch -eq ',' -and $depth -eq 0) { $argc++ }
      }
    }
    if ($pct -ne $argc) {
      $bad += "$Path placeholders=$pct args=$argc fmt=$($fmt.Substring(0, [Math]::Min(90, $fmt.Length)))"
    }
    $i = $restStart + $semi + 1
  }
  if ($bad.Count -gt 0) {
    throw ("RAISE arity mismatch:`n" + ($bad -join "`n"))
  }
}

Write-Host '=== RAISE ARITY ==='
foreach ($p in @($cogs, $privs, $recon, $round, $boot)) { Test-Final075RaiseArity $p }
Write-Host 'RAISE_ARITY_PASS'

Write-Host '=== ROUNDING SELFTEST ==='
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -f $round
if ($LASTEXITCODE -ne 0) { throw "rounding selftest exit=$LASTEXITCODE" }

function Invoke-Final075ExpectedFail {
  param([string[]]$PsqlArgs, [string]$MustMatch, [string]$Label)
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $out = (& $Psql @PsqlArgs 2>&1 | ForEach-Object { $_.ToString() }) -join "`n"
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prev
  if ($code -eq 0) { throw "$Label : expected non-zero exit. out=$out" }
  if ($out -notmatch $MustMatch) { throw "$Label : expected /$MustMatch/ got: $out" }
  Write-Host "$Label PASS"
}

Write-Host '=== NEG compile 42601 ==='
Invoke-Final075ExpectedFail -PsqlArgs @($Admin, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose', '-f', $badRaise) -MustMatch 'too few parameters specified for RAISE' -Label 'NEG_RAISE_42601'

Write-Host '=== CREATE REHEARSE DB ==='
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Db' AND pid <> pg_backend_pid();"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Db;"
& $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "CREATE DATABASE $Db;"
$Turi = "postgresql://postgres:postgres@127.0.0.1:54322/$Db"
try {
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -f $boot
  if ($LASTEXITCODE -ne 0) { throw "bootstrap exit=$LASTEXITCODE" }

  $guc = "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);"

  Write-Host '=== POS COGS VERIFY ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -c $guc -f $cogs
  if ($LASTEXITCODE -ne 0) { throw "cogs verify exit=$LASTEXITCODE" }

  Write-Host '=== POS PRIVS ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -c $guc -f $privs
  if ($LASTEXITCODE -ne 0) { throw "privs exit=$LASTEXITCODE" }

  Write-Host '=== POS RECON ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -v VERBOSITY=verbose -c $guc -f $recon
  if ($LASTEXITCODE -ne 0) { throw "recon exit=$LASTEXITCODE" }

  Write-Host '=== NEG GUC ==='
  Invoke-Final075ExpectedFail -PsqlArgs @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-c', "SELECT set_config('app.final075_wac_activate_target','wrong', false);", '-f', $cogs) -MustMatch 'GUC is not vgfsbmmcsphmuweklvby' -Label 'NEG_GUC'

  Write-Host '=== NEG restore unit 2dp ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.product_cost_events SET unit_cost = 779.26 WHERE event_type = 'cancel_restore' AND operation_id = '84531da5-c65b-4700-8ff8-a51881f1ae85';"
  if ($LASTEXITCODE -ne 0) { throw 'seed restore-unit update failed' }
  Invoke-Final075ExpectedFail -PsqlArgs @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-c', $guc, '-f', $cogs) -MustMatch 'cancel_restore unit_cost' -Label 'NEG_RESTORE_UNIT'
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.product_cost_events SET unit_cost = 779.259259 WHERE event_type = 'cancel_restore' AND operation_id = '84531da5-c65b-4700-8ff8-a51881f1ae85';"
  if ($LASTEXITCODE -ne 0) { throw 'restore unit reset failed' }

  Write-Host '=== NEG snapshot ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.order_items SET cost_price_snapshot = 800.00 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85';"
  if ($LASTEXITCODE -ne 0) { throw 'seed snapshot update failed' }
  Invoke-Final075ExpectedFail -PsqlArgs @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-c', $guc, '-f', $cogs) -MustMatch 'cost_price_snapshot' -Label 'NEG_SNAPSHOT'
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.order_items SET cost_price_snapshot = 779.26 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85';"
  if ($LASTEXITCODE -ne 0) { throw 'snapshot reset failed' }

  Write-Host '=== NEG per-order commission 400 on last W5 ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.seller_ledger SET amount = 400 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85' AND entry_type = 'accrual'; UPDATE public.seller_ledger SET amount = -400 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85' AND entry_type = 'reversal';"
  if ($LASTEXITCODE -ne 0) { throw 'seed per-order commission 400 failed' }
  Invoke-Final075ExpectedFail -PsqlArgs @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-c', $guc, '-f', $cogs) -MustMatch 'per-order commission' -Label 'NEG_PER_ORDER_COMMISSION'
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.seller_ledger SET amount = 180 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85' AND entry_type = 'accrual'; UPDATE public.seller_ledger SET amount = -180 WHERE order_id = '84531da5-c65b-4700-8ff8-a51881f1ae85' AND entry_type = 'reversal';"
  if ($LASTEXITCODE -ne 0) { throw 'reset per-order commission failed' }

  Write-Host '=== NEG aggregate missing W10 40 ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.seller_ledger SET amount = 0 WHERE order_id = '566c2120-9179-48af-ad0e-e76618abd530';"
  if ($LASTEXITCODE -ne 0) { throw 'seed aggregate W10 zero failed' }
  Invoke-Final075ExpectedFail -PsqlArgs @($Turi, '-P', 'pager=off', '--set', 'ON_ERROR_STOP=1', '-c', $guc, '-f', $cogs) -MustMatch 'W10 per-order commission' -Label 'NEG_W10_COMMISSION'
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "UPDATE public.seller_ledger SET amount = 40 WHERE order_id = '566c2120-9179-48af-ad0e-e76618abd530' AND entry_type = 'accrual'; UPDATE public.seller_ledger SET amount = -40 WHERE order_id = '566c2120-9179-48af-ad0e-e76618abd530' AND entry_type = 'reversal';"
  if ($LASTEXITCODE -ne 0) { throw 'reset W10 commission failed' }

  Write-Host '=== NEG lots GRANT ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "GRANT SELECT ON TABLE public.purchase_lots TO authenticated;"
  $privOut = & $Psql $Turi -P pager=off -c $guc -f $privs | Out-String
  if ($privOut -notmatch 'FAIL_LOTS_GRANT') { throw "expected FAIL_LOTS_GRANT, got $privOut" }
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c "REVOKE ALL ON TABLE public.purchase_lots FROM authenticated;"
  Write-Host 'NEG_LOTS_GRANT_PASS'

  Write-Host '=== POS CLOSEOUT AFTER NEG RESTORE ==='
  & $Psql $Turi -P pager=off --set ON_ERROR_STOP=1 -c $guc -f $cogs
  if ($LASTEXITCODE -ne 0) { throw "re-verify exit=$LASTEXITCODE" }
  Write-Host 'W5_CLOSEOUT_LOCAL_REHEARSE_PASS'
}
finally {
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Db' AND pid <> pg_backend_pid();" | Out-Null
  & $Psql $Admin -P pager=off --set ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $Db;"
}
