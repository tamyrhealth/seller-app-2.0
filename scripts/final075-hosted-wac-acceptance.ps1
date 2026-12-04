# JWT SETUP / WAC opening apply on hosted TEST. Does not run wac_activation.sql.
# Anon: clipboard or hidden prompt. Passwords: hidden. No npx. Secrets cleared on exit/Ctrl+C.
param(
  [string]$Confirm = '',
  [string]$Phase = 'setup-apply'
)
$ErrorActionPreference = 'Stop'
$ExpectedRef = 'vgfsbmmcsphmuweklvby'
$ForbiddenRef = 'vkdoosnksmezigdrqsxx'
if ($Confirm -notin @('HOSTED-WAC-ACCEPT-VGFSBMMCSPHMUWEKLVBY', 'SELFTEST-HOSTED-WAC-ACCEPT')) {
  throw 'Refuse: pass -Confirm HOSTED-WAC-ACCEPT-VGFSBMMCSPHMUWEKLVBY (or SELFTEST-HOSTED-WAC-ACCEPT)'
}
if ($Confirm -ne 'SELFTEST-HOSTED-WAC-ACCEPT' -and $Phase -notin @('setup-apply', 'ops', 'repair-w10', 'repair-dup-expense')) {
  throw "Refuse phase $Phase"
}

$SecretEnv = @(
  'FINAL075_TEST_ANON_KEY', 'TEST_ADMIN_PASSWORD', 'TEST_MANAGER_PASSWORD', 'TEST_SELLER_PASSWORD',
  'NEXT_PUBLIC_SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY', 'PGPASSWORD'
)
$script:SecretsCleared = $false

function Clear-Final075JwtSecrets {
  if ($script:SecretsCleared) { return }
  foreach ($k in $SecretEnv) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
  $script:SecretsCleared = $true
  Write-Host 'secrets_cleared=1'
}

function Protect-Final075History {
  try {
    Set-PSReadLineOption -AddToHistoryHandler {
      param($line)
      if ($line -match '(?i)FINAL075_TEST_ANON_KEY|TEST_ADMIN_PASSWORD|TEST_MANAGER_PASSWORD|TEST_SELLER_PASSWORD|eyJ|vkdoosnksmezigdrqsxx|PGPASSWORD') {
        return $false
      }
      return $true
    } | Out-Null
  } catch { }
}

function ConvertFrom-Final075Secure {
  param([Security.SecureString]$Secret)
  if (-not $Secret) { throw 'empty secret' }
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secret)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) | Out-Null }
}

function Extract-Final075Jwt {
  param([string]$Raw)
  if ([string]::IsNullOrWhiteSpace($Raw)) { throw 'Refuse: empty anon' }
  $m = [regex]::Match($Raw, 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+')
  if (-not $m.Success) { throw 'Refuse: value is not a JWT (need TEST Preview anon, not local demo/env label)' }
  return $m.Value
}

function Get-Final075JwtRef {
  param([string]$Jwt)
  $jwt = Extract-Final075Jwt $Jwt
  $part = ($jwt -split '\.')[1]
  $part = $part.Replace('-', '+').Replace('_', '/')
  switch ($part.Length % 4) { 2 { $part += '==' } 3 { $part += '=' } }
  $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part))
  if ($json -match [regex]::Escape($ForbiddenRef)) { throw 'Refuse: JWT mentions Production ref' }
  if ($json -match 'supabase-demo') { throw 'Refuse: local demo anon has no project ref; use TEST Preview anon' }
  $obj = $json | ConvertFrom-Json
  if (-not $obj.ref) { throw 'Refuse: local demo anon has no project ref; use TEST Preview anon' }
  return [string]$obj.ref
}

function Read-Final075Anon {
  Write-Host 'TEST Preview anon (not .env.test local demo): 1=clipboard (cleared after), 2=hidden prompt'
  $mode = Read-Host 'Choose 1 or 2'
  $anon = ''
  if ($mode -eq '1') {
    Write-Host 'Copy TEST Preview anon JWT to clipboard, then press Enter.'
    [void](Read-Host 'Ready')
    $anon = [string](Get-Clipboard -Raw)
    try { Set-Clipboard -Value ' ' } catch { }
    try { Set-Clipboard -Value '' } catch { }
  } else {
    $anon = ConvertFrom-Final075Secure (Read-Host 'TEST anon JWT (hidden)' -AsSecureString)
  }
  $anon = Extract-Final075Jwt ($anon.Trim().Trim('"').Trim("'"))
  if ($anon -match [regex]::Escape($ForbiddenRef)) { throw 'Refuse: anon mentions Production' }
  $ref = Get-Final075JwtRef $anon
  if ($ref -ne $ExpectedRef) { throw "Refuse: anon JWT ref='$ref' expected $ExpectedRef" }
  Write-Host ("anon_ref=" + $ref)
  return $anon
}

function Invoke-Final075AcceptJs {
  param([string[]]$NodeArgs)
  $ts = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts\final075-hosted-wac-acceptance.ts'
  Write-Host 'STAGE node-strip-types (no npx)'
  & node --experimental-strip-types --no-warnings $ts @NodeArgs | Out-Host
  return [int]$LASTEXITCODE
}

Protect-Final075History

$Root = Split-Path $PSScriptRoot -Parent
Set-Location $Root
$rc = 1
try {
  if ($Confirm -eq 'SELFTEST-HOSTED-WAC-ACCEPT') {
    $rc = Invoke-Final075AcceptJs @('--selftest')
    if ($rc -ne 0) { throw "selftest exit=$rc" }
    $demo = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.sig'
    $demoFailed = $false
    try { [void](Get-Final075JwtRef $demo) } catch { $demoFailed = $true }
    if (-not $demoFailed) { throw 'PS demo jwt must refuse' }
    $ok = $false
    try { [void](Extract-Final075Jwt 'not-a-key') } catch { $ok = $true }
    if (-not $ok) { throw 'PS extract must refuse junk' }
    Write-Host 'SELFTEST_PS_PASS'
    $rc = 0
  } else {
    $script:SecretsCleared = $false
    $env:FINAL075_TEST_ANON_KEY = Read-Final075Anon
    $env:TEST_ADMIN_PASSWORD = ConvertFrom-Final075Secure (Read-Host 'TEST Admin password' -AsSecureString)
    if ($Phase -eq 'ops') {
      $env:TEST_MANAGER_PASSWORD = ConvertFrom-Final075Secure (Read-Host 'TEST Manager password (required for NEG)' -AsSecureString)
      $env:TEST_SELLER_PASSWORD = ConvertFrom-Final075Secure (Read-Host 'TEST Seller password (required for NEG)' -AsSecureString)
    }
    $rc = Invoke-Final075AcceptJs @($Phase)
  }
} finally {
  Clear-Final075JwtSecrets
}
if ($rc -eq 2) {
  Write-Host 'SETUP+opening apply done. Opening will not be applied again.'
  Write-Host 'Next:'
  Write-Host 'powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\final075-hosted-wac-activate.ps1 -Confirm WAC-ACTIVATE-VGFSBMMCSPHMUWEKLVBY'
}
exit $rc
