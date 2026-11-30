# Reset password for hosted TEST admin only (admin.test@example.test).
# Service role from clipboard. Never .env.local. Never printed.
# Does not touch Production, manager, Vercel, or Git.
param(
  [switch]$KeyFromClipboard,
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'RESET-TEST-ADMIN-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected"
}
if (-not $KeyFromClipboard) {
  throw 'Refuse: copy the TEST service_role key, then re-run Windows PowerShell -STA with -KeyFromClipboard.'
}

. "$PSScriptRoot\final075-seed-auth-lib.ps1"

$AdminEmail = 'admin.test@example.test'
$TestUrl = $script:Final075TestAuthUrl
if ($TestUrl -match [regex]::Escape($script:Final075ForbiddenRef)) {
  throw 'Refuse production URL'
}

$service = $null
$password = $null
$repeat = $null
$session = $null
try {
  Write-Host 'Reading TEST service_role from clipboard (not saved, not printed).'
  $service = Read-Final075ServiceRoleFromClipboard
  try { Set-Clipboard -Value '' -ErrorAction SilentlyContinue } catch { }
  $claims = ConvertFrom-Final075JwtPayload $service
  Assert-Final075ServiceRoleJwt $claims
  $claims = $null
  Write-Host 'jwt_ok ref=vgfsbmmcsphmuweklvby role=service_role'

  $headers = @{
    apikey = $service
    Authorization = "Bearer $service"
    'Content-Type' = 'application/json'
  }

  Test-Final075ServiceRoleProbe -Headers $headers
  Write-Host 'auth_admin_probe=PASS'

  $user = Find-Final075AuthUserByEmail -Headers $headers -Email $AdminEmail
  if (-not $user -or -not $user.id) {
    throw 'Refuse: admin.test@example.test is not in hosted TEST Auth'
  }
  if (-not (Test-Final075StaffUuid ([string]$user.id))) {
    throw 'Refuse: unexpected user id'
  }
  $confirmed = -not [string]::IsNullOrWhiteSpace([string]$user.email_confirmed_at)
  $banned = -not [string]::IsNullOrWhiteSpace([string]$user.banned_until)
  Write-Host ("auth_user_found=True confirmed=$confirmed banned=$banned")
  if (-not $confirmed) { throw 'Refuse: TEST admin email is not confirmed' }
  if ($banned) { throw 'Refuse: TEST admin is banned' }

  $profileUri = "$TestUrl/rest/v1/profiles?id=eq.$($user.id)&select=role,is_active"
  if ($profileUri -match [regex]::Escape($script:Final075ForbiddenRef)) {
    throw 'Refuse production URL'
  }
  $profileResp = Invoke-WebRequest -Method Get -Uri $profileUri -Headers $headers -UseBasicParsing
  $profiles = $profileResp.Content | ConvertFrom-Json
  if (-not $profiles -or @($profiles).Count -ne 1) {
    throw 'Refuse: profiles row for TEST admin is missing'
  }
  $profile = @($profiles)[0]
  $role = [string]$profile.role
  $active = [string]$profile.is_active
  Write-Host ("profile_role=$role is_active=$active")
  if ($role -ne 'admin') { throw 'Refuse: profiles.role is not admin' }
  if ($profile.is_active -eq $false) { throw 'Refuse: TEST admin profile is inactive' }

  Write-Host 'Enter a new TEST admin password (hidden, twice). Manager is not changed.'
  $p1 = Read-Host 'New TEST admin password' -AsSecureString
  $p2 = Read-Host 'Repeat' -AsSecureString
  $b1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1)
  $b2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2)
  try {
    $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b1)
    $repeat = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b2)
  } finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b1) | Out-Null
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b2) | Out-Null
  }
  if ([string]::IsNullOrWhiteSpace($password) -or $password.Length -lt 10) {
    throw 'Password must be at least 10 characters'
  }
  if ($password -cne $repeat) { throw 'Passwords do not match' }

  $putUri = "$TestUrl/auth/v1/admin/users/$($user.id)"
  if ($putUri -match [regex]::Escape($script:Final075ForbiddenRef)) {
    throw 'Refuse production URL'
  }
  $putBody = @{ password = $password; email_confirm = $true } | ConvertTo-Json -Compress
  Invoke-RestMethod -Method Put -Uri $putUri -Headers $headers -Body $putBody | Out-Null
  Write-Host 'password_put=PASS'

  $grantUri = "$TestUrl/auth/v1/token?grant_type=password"
  if ($grantUri -match [regex]::Escape($script:Final075ForbiddenRef)) {
    throw 'Refuse production URL'
  }
  $grantBody = @{ email = $AdminEmail; password = $password } | ConvertTo-Json -Compress
  $grant = Invoke-RestMethod -Method Post -Uri $grantUri -Headers @{
    apikey = $service
    'Content-Type' = 'application/json'
  } -Body $grantBody
  $ok = -not [string]::IsNullOrWhiteSpace([string]$grant.access_token)
  $session = $grant
  $grant = $null
  if (-not $ok) { throw 'Refuse: TEST Auth password grant failed after reset' }
  Write-Host 'password_grant=PASS'
  Write-Host 'RESET_TEST_ADMIN_PASS'
}
finally {
  $password = $null
  $repeat = $null
  $service = $null
  $session = $null
  $headers = $null
  $putBody = $null
  $grantBody = $null
  $user = $null
  $profile = $null
  $claims = $null
  try { Set-Clipboard -Value '' -ErrorAction SilentlyContinue } catch { }
}
