# Hosted TEST: read-only post-cancel verify, then opening snapshot reset if drifted.
# One hidden TEST DB password. Does not cancel orders. Does not activate WAC. Does not touch Production.
# Do not run until local rehearsal PASS.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'WAC-OPENING-REPAIR-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$verify = Join-Path $Root 'supabase\test\run_final075_hosted_post_cancel_verify.sql'
$reset = Join-Path $Root 'supabase\test\run_final075_wac_opening_reset_hosted.sql'
foreach ($p in @($verify, $reset)) {
  if (-not (Test-Path $p)) { throw "missing $p" }
}
$text = Get-Content -LiteralPath $reset -Raw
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
  Write-Host '=== POST-CANCEL VERIFY (read-only) ==='
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $verify
    if ($LASTEXITCODE -ne 0) { throw "post-cancel verify psql exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host '=== WAC OPENING RESET (TEST pin) ==='
  & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
    -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
    -f $reset
  if ($LASTEXITCODE -ne 0) { throw "opening reset psql exit=$LASTEXITCODE" }
  Write-Host 'HOSTED_WAC_OPENING_REPAIR_PASS'
  Write-Host 'Next JWT opening apply (SETUP will SKIP if operations already active):'
  Write-Host 'powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-wac-acceptance.ps1 -Confirm HOSTED-WAC-ACCEPT-VGFSBMMCSPHMUWEKLVBY -Phase setup-apply'
} finally {
  Clear-Final075TestEnv
}
