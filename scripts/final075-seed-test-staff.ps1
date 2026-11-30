# Hosted TEST only: ensure manager+seller Auth+profiles, set passwords (hidden).
# Synthetic emails. Clipboard TEST service_role. Does not touch admin password or Production.
param(
  [switch]$KeyFromClipboard,
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'SEED-TEST-STAFF-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) { throw "Refuse: pass -Confirm $Expected" }
if (-not $KeyFromClipboard) {
  throw 'Refuse: copy TEST service_role, then Windows PowerShell -STA -KeyFromClipboard.'
}

. "$PSScriptRoot\final075-seed-auth-lib.ps1"
$TestUrl = $script:Final075TestAuthUrl
if ($TestUrl -match [regex]::Escape($script:Final075ForbiddenRef)) { throw 'Refuse production URL' }

$ManagerEmail = 'manager.test@example.test'
$SellerEmail = 'seller.test@example.test'

function Read-HiddenPair([string]$Label) {
  $p1 = Read-Host "New $Label password" -AsSecureString
  $p2 = Read-Host 'Repeat' -AsSecureString
  $b1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1)
  $b2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2)
  try {
    $a = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b1)
    $b = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b2)
  } finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b1) | Out-Null
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b2) | Out-Null
  }
  if ([string]::IsNullOrWhiteSpace($a) -or $a.Length -lt 10) { throw "$Label password must be at least 10 characters" }
  if ($a -cne $b) { throw "$Label passwords do not match" }
  return $a
}

function Set-AuthPassword([hashtable]$Headers, [string]$UserId, [string]$Password) {
  $putUri = "$TestUrl/auth/v1/admin/users/$UserId"
  if ($putUri -match [regex]::Escape($script:Final075ForbiddenRef)) { throw 'Refuse production URL' }
  Invoke-RestMethod -Method Put -Uri $putUri -Headers $Headers -Body (@{ password = $Password; email_confirm = $true } | ConvertTo-Json -Compress) | Out-Null
}

function Test-PasswordGrant([string]$Apikey, [string]$Email, [string]$Password) {
  $grantUri = "$TestUrl/auth/v1/token?grant_type=password"
  $grant = Invoke-RestMethod -Method Post -Uri $grantUri -Headers @{ apikey = $Apikey; 'Content-Type' = 'application/json' } -Body (@{ email = $Email; password = $Password } | ConvertTo-Json -Compress)
  if ([string]::IsNullOrWhiteSpace([string]$grant.access_token)) { throw "Refuse: password grant failed for $Email" }
}

function Ensure-Profile([hashtable]$Headers, [string]$Id, [string]$Role, [string]$Name) {
  if (-not (Test-Final075StaffUuid $Id)) { throw 'Refuse: unexpected user id' }
  $getUri = "$TestUrl/rest/v1/profiles?id=eq.$Id&select=id,role,is_active"
  $rows = Invoke-RestMethod -Method Get -Uri $getUri -Headers $Headers
  $existing = @($rows)
  if ($existing.Count -gt 0) {
    $have = [string]$existing[0].role
    if ($have -ne $Role) { throw "Refuse: profile role mismatch have=$have want=$Role" }
    return
  }
  $ins = @{ id = $Id; role = $Role; display_name = $Name; is_active = $true } | ConvertTo-Json -Compress
  Invoke-RestMethod -Method Post -Uri "$TestUrl/rest/v1/profiles" -Headers $Headers -Body $ins | Out-Null
}

$service = $null
$mgrPass = $null
$selPass = $null
try {
  $service = Read-Final075ServiceRoleFromClipboard
  try { Set-Clipboard -Value '' -ErrorAction SilentlyContinue } catch { }
  Assert-Final075ServiceRoleJwt (ConvertFrom-Final075JwtPayload $service)
  Write-Host 'jwt_ok ref=vgfsbmmcsphmuweklvby role=service_role'
  $headers = @{
    apikey = $service
    Authorization = "Bearer $service"
    'Content-Type' = 'application/json'
    Prefer = 'return=minimal'
  }
  Test-Final075ServiceRoleProbe -Headers $headers

  $mgrPass = Read-HiddenPair 'TEST manager'
  $selPass = Read-HiddenPair 'TEST seller'

  $manager = Find-Final075AuthUserByEmail -Headers $headers -Email $ManagerEmail
  if (-not $manager -or -not $manager.id) { throw 'Refuse: manager.test@example.test missing in Auth' }
  Set-AuthPassword $headers ([string]$manager.id) $mgrPass
  Ensure-Profile $headers ([string]$manager.id) 'manager' 'TEST Manager'
  Test-PasswordGrant $service $ManagerEmail $mgrPass
  Write-Host 'manager_ready=PASS'

  $seller = Find-Final075AuthUserByEmail -Headers $headers -Email $SellerEmail
  if (-not $seller -or -not $seller.id) {
    $created = New-Final075AuthUser -Headers $headers -Email $SellerEmail -Password $selPass -Role 'seller' -Name 'TEST Seller'
    if (-not $created -or -not $created.id) {
      $seller = Find-Final075AuthUserByEmail -Headers $headers -Email $SellerEmail
    } else {
      $seller = $created
    }
  }
  if (-not $seller -or -not $seller.id) { throw 'Refuse: could not create seller.test@example.test' }
  Set-AuthPassword $headers ([string]$seller.id) $selPass
  Ensure-Profile $headers ([string]$seller.id) 'seller' 'TEST Seller'
  Test-PasswordGrant $service $SellerEmail $selPass
  Write-Host 'seller_ready=PASS'
  Write-Host 'SEED_TEST_STAFF_DONE'
} finally {
  $service = $null
  $mgrPass = $null
  $selPass = $null
  $headers = $null
  try { Set-Clipboard -Value '' -ErrorAction SilentlyContinue } catch { }
}
