# Local guards for FINAL-07.4.2. No hosted HTTP, no real service_role, no secret print.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\final075-seed-auth-lib.ps1"

function New-Final075FakeJwt {
  param($Payload)
  $headerJson = '{"alg":"none","typ":"JWT"}'
  $payloadJson = $Payload | ConvertTo-Json -Compress
  $h = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($headerJson)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
  $p = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payloadJson)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
  return "$h.$p.sig"
}

$pass = 0
function Assert-Step([string]$name, [scriptblock]$body, [string]$expectError) {
  $script:threw = $null
  try { & $body | Out-Null } catch { $script:threw = $_.Exception.Message }
  if ($expectError) {
    if (-not $script:threw) { throw "FAIL ${name}: expected error" }
    if ($script:threw -notmatch [regex]::Escape($expectError) -and $script:threw -notlike "*$expectError*") {
      throw "FAIL ${name}: unexpected error"
    }
  } else {
    if ($script:threw) { throw "FAIL ${name}: $($script:threw)" }
  }
  $script:pass++
  Write-Host "PASS $name"
}

Assert-Step 'trim-outer-newline' {
  $v = Get-Final075SanitizedServiceRole "  abc.def.ghi`r`n"
  if ($v -ne 'abc.def.ghi') { throw 'trim mismatch' }
} $null

Assert-Step 'reject-empty' {
  Get-Final075SanitizedServiceRole "  `n`t  "
} 'Empty service_role'

Assert-Step 'reject-internal-control' {
  Get-Final075SanitizedServiceRole ("abc" + [char]1 + "def.ghi")
} 'internal control'

Assert-Step 'reject-internal-space' {
  Get-Final075SanitizedServiceRole 'abc def.ghi'
} 'internal whitespace'

# Hosted legacy service_role API key claims (unsigned synthetic; no real secret).
$good = New-Final075FakeJwt @{
  iss = 'supabase'
  role = 'service_role'
  exp = 1983812996
  iat = 1668248996
  ref = 'vgfsbmmcsphmuweklvby'
}
Assert-Step 'accept-hosted-legacy-service-role' {
  $c = ConvertFrom-Final075JwtPayload $good
  if ([string]$c.iss -ne 'supabase') { throw 'expected iss=supabase' }
  Assert-Final075ServiceRoleJwt $c
} $null

$urlIss = New-Final075FakeJwt @{
  role = 'service_role'
  ref = 'vgfsbmmcsphmuweklvby'
  iss = 'https://vgfsbmmcsphmuweklvby.supabase.co/auth/v1'
}
Assert-Step 'accept-test-url-iss' {
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $urlIss)
} $null

$anon = New-Final075FakeJwt @{
  iss = 'supabase'
  role = 'anon'
  ref = 'vgfsbmmcsphmuweklvby'
}
Assert-Step 'reject-anon' {
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $anon)
} 'not service_role'

$prod = New-Final075FakeJwt @{
  iss = 'supabase'
  role = 'service_role'
  ref = 'vkdoosnksmezigdrqsxx'
}
Assert-Step 'reject-prod-ref' {
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $prod)
} 'not hosted TEST'

$wrongIss = New-Final075FakeJwt @{
  role = 'service_role'
  ref = 'vgfsbmmcsphmuweklvby'
  iss = 'https://vkdoosnksmezigdrqsxx.supabase.co/auth/v1'
}
Assert-Step 'reject-prod-iss' {
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $wrongIss)
} 'production'

$unknownIss = New-Final075FakeJwt @{
  iss = 'other'
  role = 'service_role'
  ref = 'vgfsbmmcsphmuweklvby'
}
Assert-Step 'reject-unknown-iss' {
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $unknownIss)
} 'issuer is not hosted TEST'

Assert-Step 'reject-not-jwt' {
  ConvertFrom-Final075JwtPayload 'not-a-jwt'
} 'not a JWT'

try {
  Set-Clipboard -Value ("`n  $good`r`n")
  $fromClip = Read-Final075ServiceRoleFromClipboard
  if ($fromClip -ne $good) { throw 'clipboard trim mismatch' }
  $clipClaims = ConvertFrom-Final075JwtPayload $fromClip
  Assert-Final075ServiceRoleJwt $clipClaims
  $fromClip = $null
  $pass++
  Write-Host 'PASS clipboard-get-trim-jwt'
} finally {
  try { Set-Clipboard -Value '' } catch { }
}

try {
  Set-Clipboard -Value ("abc" + [char]2 + "def")
  $script:threw = $null
  try { Read-Final075ServiceRoleFromClipboard | Out-Null } catch { $script:threw = $_.Exception.Message }
  if (-not $script:threw -or $script:threw -notmatch 'control') { throw 'FAIL clipboard-reject-control' }
  $pass++
  Write-Host 'PASS clipboard-reject-control'
} finally {
  try { Set-Clipboard -Value '' } catch { }
}

$seedScript = Join-Path $PSScriptRoot 'final075-seed-auth.ps1'
$probe = powershell.exe -NoProfile -Command "Set-Location -LiteralPath '$PSScriptRoot\..'; `$ErrorActionPreference='Stop'; try { & '$seedScript' -Confirm 'SEED-TEST-AUTH-VGFSBMMCSPHMUWEKLVBY'; 'UNEXPECTED_OK' } catch { `$_.Exception.Message }"
$probeText = (@($probe) | Out-String)
if ($probeText -match 'UNEXPECTED_OK') { throw 'FAIL script-requires-clipboard-switch: ran without KeyFromClipboard' }
if ($probeText -notmatch 'KeyFromClipboard') { throw 'FAIL script-requires-clipboard-switch: missing KeyFromClipboard refuse' }
$pass++
Write-Host 'PASS script-requires-clipboard-switch'

$built = Get-Final075ProfileBootstrapSql -Rows @(
  @{ id = 'b2b6ba7b-212b-4bfe-841d-60d32020f574'; role = 'admin'; name = 'TEST Admin' },
  @{ id = '1005e3a4-70dd-4169-ba17-71dc75ec6bbb'; role = 'manager'; name = 'TEST Manager' }
)
if ($built -notmatch 'session_replication_role = replica') { throw 'FAIL bootstrap sql missing replica LOCAL' }
if ($built -notmatch 'b2b6ba7b-212b-4bfe-841d-60d32020f574') { throw 'FAIL bootstrap sql missing admin id' }
if ($built -match 'vkdoosnksmezigdrqsxx') { throw 'FAIL bootstrap sql mentions production' }
$pass++
Write-Host 'PASS bootstrap-sql-shape'

Assert-Step 'reject-bootstrap-bad-role' {
  Get-Final075ProfileBootstrapSql -Rows @(@{ id = 'b2b6ba7b-212b-4bfe-841d-60d32020f574'; role = 'seller'; name = 'x' })
} 'staff role must be admin or manager'

Write-Host "SEED_AUTH_SELFTEST_PASS steps=$pass"
