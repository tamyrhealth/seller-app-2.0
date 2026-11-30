# Shared helpers for FINAL-07.4.2 TEST Auth seed. Never prints secrets.
$ErrorActionPreference = 'Stop'
$script:Final075TestProjectRef = 'vgfsbmmcsphmuweklvby'
$script:Final075ForbiddenRef = 'vkdoosnksmezigdrqsxx'
$script:Final075TestAuthUrl = "https://$($script:Final075TestProjectRef).supabase.co"

function Get-Final075SanitizedServiceRole {
  param([AllowNull()][string]$Raw)
  if ($null -eq $Raw) {
    throw 'Empty service_role'
  }
  $trimmed = $Raw.Trim()
  if ([string]::IsNullOrEmpty($trimmed)) {
    throw 'Empty service_role'
  }
  if ($trimmed -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]') {
    throw 'Refuse: service_role contains internal control characters'
  }
  if ($trimmed -match '\s') {
    throw 'Refuse: service_role contains internal whitespace'
  }
  return $trimmed
}

function ConvertFrom-Final075JwtPayload {
  param([string]$Jwt)
  if ([string]::IsNullOrEmpty($Jwt)) {
    throw 'Refuse: service_role is not a JWT'
  }
  $parts = $Jwt.Split('.')
  if ($parts.Count -ne 3 -or [string]::IsNullOrEmpty($parts[0]) -or [string]::IsNullOrEmpty($parts[1]) -or [string]::IsNullOrEmpty($parts[2])) {
    throw 'Refuse: service_role is not a JWT'
  }
  $payload = $parts[1].Replace('-', '+').Replace('_', '/')
  switch ($payload.Length % 4) {
    2 { $payload += '==' }
    3 { $payload += '=' }
    1 { throw 'Refuse: service_role JWT payload is invalid' }
  }
  try {
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload))
    return ($json | ConvertFrom-Json)
  } catch {
    throw 'Refuse: service_role JWT payload is invalid'
  }
}

function Assert-Final075ServiceRoleJwt {
  param($Claims)
  if ($null -eq $Claims) {
    throw 'Refuse: service_role JWT payload is empty'
  }
  $role = [string]$Claims.role
  $ref = [string]$Claims.ref
  $iss = [string]$Claims.iss
  if ($role -ne 'service_role') {
    throw 'Refuse: JWT role is not service_role'
  }
  if ($ref -ne $script:Final075TestProjectRef) {
    throw 'Refuse: JWT ref is not hosted TEST'
  }
  if ($iss -match [regex]::Escape($script:Final075ForbiddenRef)) {
    throw 'Refuse: JWT issuer mentions production'
  }
  # Hosted legacy API keys use iss="supabase"; project binding is the ref claim.
  $legacyIss = ($iss -eq 'supabase')
  $testUrlIss = ($iss -match [regex]::Escape($script:Final075TestProjectRef))
  if (-not $legacyIss -and -not $testUrlIss) {
    throw 'Refuse: JWT issuer is not hosted TEST'
  }
}

function Read-Final075ServiceRoleFromClipboard {
  $clip = $null
  try {
    $clip = Get-Clipboard -Raw -ErrorAction Stop
  } catch {
    throw 'Clipboard unavailable. Re-run Windows PowerShell with -STA -KeyFromClipboard after copying the TEST service_role key.'
  }
  try {
    return (Get-Final075SanitizedServiceRole ([string]$clip))
  } finally {
    $clip = $null
  }
}

function Invoke-Final075AuthAdminGet {
  param(
    [hashtable]$Headers,
    [string]$PathAndQuery
  )
  $uri = "$($script:Final075TestAuthUrl)$PathAndQuery"
  if ($uri -match [regex]::Escape($script:Final075ForbiddenRef)) {
    throw 'Refuse production URL'
  }
  return Invoke-WebRequest -Method Get -Uri $uri -Headers $Headers -UseBasicParsing
}

function Test-Final075ServiceRoleProbe {
  param([hashtable]$Headers)
  $resp = Invoke-Final075AuthAdminGet -Headers $Headers -PathAndQuery '/auth/v1/admin/users?page=1&per_page=1'
  if ([int]$resp.StatusCode -ne 200) {
    throw "Refuse: TEST Auth Admin probe failed (HTTP $($resp.StatusCode))"
  }
}

function Find-Final075AuthUserByEmail {
  param(
    [hashtable]$Headers,
    [string]$Email
  )
  $resp = Invoke-Final075AuthAdminGet -Headers $Headers -PathAndQuery '/auth/v1/admin/users?page=1&per_page=200'
  $parsed = $resp.Content | ConvertFrom-Json
  $users = @()
  if ($parsed.users) { $users = @($parsed.users) }
  elseif ($parsed -is [System.Array]) { $users = @($parsed) }
  foreach ($u in $users) {
    if ([string]$u.email -eq $Email) { return $u }
  }
  return $null
}

function New-Final075AuthUser {
  param(
    [hashtable]$Headers,
    [string]$Email,
    [string]$Password,
    [string]$Role,
    [string]$Name
  )
  $uri = "$($script:Final075TestAuthUrl)/auth/v1/admin/users"
  $bodyObj = @{
    email = $Email
    password = $Password
    email_confirm = $true
    user_metadata = @{ role = $Role; full_name = $Name; fictional = $true }
  }
  $body = $bodyObj | ConvertTo-Json -Compress
  try {
    return Invoke-RestMethod -Method Post -Uri $uri -Headers $Headers -Body $body
  } catch {
    $code = 0
    if ($_.Exception.Response) {
      $code = [int]$_.Exception.Response.StatusCode
    }
    if ($code -eq 422 -or $code -eq 409) {
      return $null
    }
    throw "Auth create failed for $Role (HTTP $code)"
  }
}

function Test-Final075StaffUuid {
  param([string]$Id)
  return ($Id -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
}

function Test-Final075StaffRole {
  param([string]$Role)
  return ($Role -eq 'admin' -or $Role -eq 'manager')
}

function Convert-Final075SqlLiteral {
  param([string]$Text)
  if ($null -eq $Text) { return '' }
  return ($Text -replace "'", "''")
}

# Bootstrap missing staff profiles. Does not DROP/DISABLE triggers and does not
# rewrite privilege/session functions. SET LOCAL replica is required only for
# INSERT of the first admin/manager: is_admin() is false until an admin row exists,
# and JWT service_role does not satisfy get_user_role(). Replica ends with the transaction.
function Get-Final075ProfileBootstrapSql {
  param([Parameter(Mandatory = $true)][object[]]$Rows)
  if (-not $Rows -or $Rows.Count -lt 1) { throw 'Refuse: no profile rows' }
  $values = @()
  foreach ($row in $Rows) {
    $id = [string]$row.id
    $role = [string]$row.role
    $name = Convert-Final075SqlLiteral ([string]$row.name)
    if (-not (Test-Final075StaffUuid $id)) { throw 'Refuse: unexpected user id' }
    if (-not (Test-Final075StaffRole $role)) { throw 'Refuse: staff role must be admin or manager' }
    if ([string]::IsNullOrWhiteSpace($name)) { throw 'Refuse: empty display_name' }
    $values += "    ('$id'::uuid, '$role'::text, '$name'::text)"
  }
  $list = $values -join ",`n"
  return @"
DO `$seed`$
DECLARE
  r record;
  v_have text;
  v_need boolean := false;
BEGIN
  FOR r IN SELECT * FROM (VALUES
$list
  ) AS t(id, role, name)
  LOOP
    IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = r.id) THEN
      v_need := true;
    END IF;
  END LOOP;

  IF v_need THEN
    BEGIN
      EXECUTE 'SET LOCAL session_replication_role = replica';
    EXCEPTION WHEN insufficient_privilege THEN
      RAISE EXCEPTION 'Refuse: Session pooler cannot SET session_replication_role=replica; first admin INSERT is blocked by profiles_prevent_privilege_escalation (is_admin requires an existing admin profile).';
    END;
  END IF;

  FOR r IN SELECT * FROM (VALUES
$list
  ) AS t(id, role, name)
  LOOP
    SELECT p.role INTO v_have FROM public.profiles p WHERE p.id = r.id;
    IF NOT FOUND THEN
      INSERT INTO public.profiles (id, role, display_name, is_active)
      VALUES (r.id, r.role, r.name, true);
    ELSIF v_have IS DISTINCT FROM r.role THEN
      RAISE EXCEPTION 'Refuse: existing profile role mismatch id=% have=% want=%', r.id, v_have, r.role;
    ELSE
      UPDATE public.profiles
         SET display_name = r.name, is_active = true
       WHERE id = r.id
         AND (display_name IS DISTINCT FROM r.name OR is_active IS DISTINCT FROM true);
    END IF;
  END LOOP;
END
`$seed`$;
"@
}
