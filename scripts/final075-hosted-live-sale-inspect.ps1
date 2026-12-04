# Read-only hosted TEST inspect of the live confirmed sale that blocks WAC activation.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
$Expected = 'LIVE-SALE-INSPECT-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$pre = Join-Path $Root 'supabase\test\run_final075_hosted_live_sale_inspect.sql'
if (-not (Test-Path $pre)) { throw "missing $pre" }

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  $env:PGOPTIONS = '--default-transaction-read-only=on'
  try {
    & $psql @conn --set ON_ERROR_STOP=1 -v VERBOSITY=verbose `
      -c "SELECT set_config('app.final075_wac_activate_target','vgfsbmmcsphmuweklvby', false);" `
      -f $pre
    if ($LASTEXITCODE -ne 0) { throw "inspect psql exit=$LASTEXITCODE" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
  Write-Host 'LIVE_SALE_INSPECT_DONE'
} finally {
  Clear-Final075TestEnv
}
