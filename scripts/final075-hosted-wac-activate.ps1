# Hosted TEST WAC activation. Do not run until cleanup + SETUP + opening apply are done.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'WAC-ACTIVATE-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_wac_activation_hosted.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }
$text = Get-Content -LiteralPath $sql -Raw
foreach ($bad in @(
  '(?i)DROP\s+TABLE', '(?i)DROP\s+SCHEMA', '(?i)\bTRUNCATE\b',
  '(?i)CREATE\s+EVENT\s+TRIGGER', 'vkdoosnksmezigdrqsxx'
)) {
  if ($text -match $bad) { throw "Refuse: activation SQL matches $bad" }
}
if ($text -match "(?i)current_database\(\)\s+IN\s*\(\s*'postgres'") {
  throw 'Refuse: this script must not use the maintenance-dbname heuristic'
}
if ($text -notmatch '(?i)\bBEGIN\s*;' -or $text -notmatch '(?i)\bCOMMIT\s*;') {
  throw 'Refuse: activation must be one transaction'
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  $pre = Join-Path $Root 'supabase\test\run_final075_wac_activation_hosted_preflight.sql'
  if (-not (Test-Path $pre)) { throw "missing $pre" }
  Write-Host '=== HOSTED WAC ACTIVATE PREFLIGHT ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $pre
    if ($LASTEXITCODE -ne 0) { throw "wac activate preflight psql exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host '=== HOSTED WAC ACTIVATE (TEST pin vgfsbmmcsphmuweklvby) ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $sql
  if ($LASTEXITCODE -ne 0) { throw "wac activate psql exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_WAC_ACTIVATED'
} finally {
  Clear-Final075TestEnv
}
