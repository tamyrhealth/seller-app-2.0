# Create fictional Auth users on hosted TEST via official Auth Admin API,
# then bootstrap matching profiles without weakening RLS/GRANT/triggers.
# Staff only: admin + manager. Sellers are created in UI during FINAL-07.5 SETUP.
# Service role comes from clipboard (-KeyFromClipboard). Never from .env.local, never printed.
param(
  [switch]$KeyFromClipboard,
  [string]$Confirm = ''
)
$ErrorActionPreference = 'Stop'
$Expected = 'SEED-TEST-AUTH-VGFSBMMCSPHMUWEKLVBY'
if ($Confirm -ne $Expected) {
  throw "Refuse: pass -Confirm $Expected after HOSTED_TEST_SCHEMA_PASS."
}

. "$PSScriptRoot\final075-seed-auth-lib.ps1"
. "$PSScriptRoot\final075-pg.ps1"

$TestUrl = $script:Final075TestAuthUrl
if ($TestUrl -match 'vkdoosnksmezigdrqsxx') { throw 'Refuse production URL' }

$service = $null
$password = $null
try {
  if (-not $KeyFromClipboard) {
    throw 'Refuse: copy the TEST service_role key, then re-run with -STA -KeyFromClipboard. Read-Host paste is not supported.'
  }
  Write-Host 'Reading TEST service_role from clipboard (not saved, not printed).'
  $service = Read-Final075ServiceRoleFromClipboard
  $claims = ConvertFrom-Final075JwtPayload $service
  Assert-Final075ServiceRoleJwt $claims
  $claims = $null

  $headers = @{
    apikey = $service
    Authorization = "Bearer $service"
    'Content-Type' = 'application/json'
  }

  Write-Host 'Probing TEST Auth Admin API (GET, no mutation).'
  Test-Final075ServiceRoleProbe -Headers $headers

  $users = @(
    @{ email = 'admin.test@example.test'; role = 'admin'; name = 'TEST Admin' },
    @{ email = 'manager.test@example.test'; role = 'manager'; name = 'TEST Manager' }
  )

  $resolved = @()
  $missingAuth = @()
  foreach ($u in $users) {
    $existing = Find-Final075AuthUserByEmail -Headers $headers -Email $u.email
    if ($existing -and $existing.id) {
      Write-Host "auth exists role=$($u.role) id=$($existing.id)"
      $resolved += [pscustomobject]@{ id = $existing.id; role = $u.role; email = $u.email; name = $u.name }
      continue
    }
    $missingAuth += $u
  }

  if ($missingAuth.Count -gt 0) {
    Write-Host 'Shared password for new TEST staff (hidden). Existing Auth users are not updated.'
    $psec = Read-Host 'TEST staff password' -AsSecureString
    $pbstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($psec)
    try { $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pbstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pbstr) | Out-Null }
    if ([string]::IsNullOrWhiteSpace($password) -or $password.Length -lt 10) {
      throw 'Password must be at least 10 characters'
    }
    foreach ($u in $missingAuth) {
      $resp = New-Final075AuthUser -Headers $headers -Email $u.email -Password $password -Role $u.role -Name $u.name
      if (-not $resp -or -not $resp.id) {
        $existing = Find-Final075AuthUserByEmail -Headers $headers -Email $u.email
        if (-not $existing -or -not $existing.id) { throw "Auth create failed for $($u.role)" }
        Write-Host "auth exists role=$($u.role) id=$($existing.id)"
        $resolved += [pscustomobject]@{ id = $existing.id; role = $u.role; email = $u.email; name = $u.name }
        continue
      }
      Write-Host "auth created role=$($u.role) id=$($resp.id)"
      $resolved += [pscustomobject]@{ id = $resp.id; role = $u.role; email = $u.email; name = $u.name }
    }
  } else {
    Write-Host 'Auth users already present. Passwords not changed.'
  }

  $password = $null
  $bootstrapSql = Get-Final075ProfileBootstrapSql -Rows $resolved

  Set-Final075TestEnv
  try {
    Assert-Final075TestTarget
    Write-Host 'Reading actual public.profiles (partial seed must not assume rollback).'
    Invoke-Final075Sql -Sql "SELECT id::text, role, is_active FROM public.profiles ORDER BY role, id;" -ReadOnly | Out-Host
    Write-Host 'Bootstrapping missing staff profiles (replica LOCAL only if INSERT is required).'
    Invoke-Final075Sql -Sql $bootstrapSql | Out-Host
    Invoke-Final075Sql -Sql @"
SELECT 'profiles' AS k, COUNT(*)::text AS v FROM public.profiles
UNION ALL SELECT 'admin', COUNT(*)::text FROM public.profiles WHERE role = 'admin'
UNION ALL SELECT 'manager', COUNT(*)::text FROM public.profiles WHERE role = 'manager'
UNION ALL SELECT 'seller', COUNT(*)::text FROM public.profiles WHERE role = 'seller'
UNION ALL SELECT 'cities', COUNT(*)::text FROM public.cities
UNION ALL SELECT 'products', COUNT(*)::text FROM public.products
UNION ALL SELECT 'orders', COUNT(*)::text FROM public.orders
ORDER BY 1;
"@ -ReadOnly | Out-Host
    Invoke-Final075Sql -Sql @"
SELECT tgname
FROM pg_trigger
WHERE tgrelid = 'public.profiles'::regclass AND NOT tgisinternal
ORDER BY 1;
"@ -ReadOnly | Out-Host
    Write-Host 'Sellers are not seeded. Create them in /admin/setup during FINAL-07.5.'
    Write-Host 'SEED_AUTH_PROFILES_READY'
  } finally {
    Clear-Final075TestEnv
  }
} finally {
  $service = $null
  $password = $null
  $headers = $null
}
