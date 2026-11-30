# TEST-only GRANT SELECT on public.profiles to authenticated.
param(
  [switch]$PasswordFromClipboard,
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'GRANT-PROFILES-SELECT-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}

. "$PSScriptRoot\final075-pg.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sql = Join-Path $Root 'supabase\test\run_final075_grant_profiles_select.sql'
if (-not (Test-Path $sql)) { throw "missing $sql" }

# Never reuse a leftover PGPASSWORD from a previous TEST session for this GRANT.
Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue

if ($PasswordFromClipboard) {
  Assert-Final075NoProductionRefInEnv
  $clip = $null
  try { $clip = [string](Get-Clipboard -Raw -ErrorAction Stop) } catch { throw 'Clipboard unavailable' }
  try {
    $plain = $clip.Trim()
    if ([string]::IsNullOrWhiteSpace($plain)) { throw 'Empty clipboard password' }
    if ($plain -match [regex]::Escape($ForbiddenRef)) { throw 'Refuse: clipboard mentions production' }
    if (($plain.Split('.').Count -eq 3) -and $plain.StartsWith('eyJ')) {
      throw 'Refuse: clipboard looks like a JWT. Copy the TEST database password, not service_role.'
    }
    $env:PGPASSWORD = $plain
    $env:PGHOST = $ExpectedPoolerHost
    $env:PGPORT = $ExpectedPort
    $env:PGUSER = $ExpectedUser
    $env:PGDATABASE = $ExpectedDatabase
    $env:PGSSLMODE = 'require'
  } finally {
    $clip = $null
    $plain = $null
    try { Set-Clipboard -Value '' -ErrorAction SilentlyContinue } catch { }
  }
}

Set-Final075TestEnv
try {
  Assert-Final075TestTarget
  Write-Host '=== applying TEST GRANT SELECT profiles ==='
  Invoke-Final075SqlFile -Path $sql
  Write-Host 'GRANT_PROFILES_SELECT_DONE'
} finally {
  Clear-Final075TestEnv
}
