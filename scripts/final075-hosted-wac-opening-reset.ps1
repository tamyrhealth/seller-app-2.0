# TEST-only. Clear WAC opening snapshot after the stray live sale is canceled via RPC.
# Hidden DB password. Does not cancel orders. Does not activate WAC. Does not touch Production.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'WAC-OPENING-RESET-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_wac_opening_reset_hosted.sql'
$pre = Join-Path $Root 'supabase\test\run_final075_hosted_live_sale_inspect.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }
$text = Get-Content -LiteralPath $sql -Raw
foreach ($bad in @(
  '(?i)DROP\s+TABLE', '(?i)DROP\s+SCHEMA', '(?i)\bTRUNCATE\b',
  '(?i)CREATE\s+EVENT\s+TRIGGER', 'vkdoosnksmezigdrqsxx'
)) {
  if ($text -match $bad) { throw "Refuse: reset SQL matches $bad" }
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  Write-Host '=== LIVE SALE INSPECT (read-only) ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $pre
    if ($LASTEXITCODE -ne 0) { throw "inspect psql exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host '=== WAC OPENING RESET (TEST pin) ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $sql
  if ($LASTEXITCODE -ne 0) { throw "opening reset psql exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_WAC_OPENING_RESET_PASS'
} finally {
  Clear-Final075TestEnv
}
