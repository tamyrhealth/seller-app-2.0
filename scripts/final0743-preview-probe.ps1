# Read-only Preview probe. Does not print secrets, emails, tokens, or UUIDs.
param(
  [Parameter(Mandatory = $true)][string]$PreviewBase,
  [ValidateSet('admin', 'manager', 'none')][string]$As = 'admin'
)

$ErrorActionPreference = 'Stop'
$TEST_REF = 'vgfsbmmcsphmuweklvby'
$PROD_REF = 'vkdoosnksmezigdrqsxx'

function Fail([string]$msg) {
  Write-Host "PROBE_FAIL $msg"
  exit 2
}

function ReadDotEnv([string]$path) {
  $map = @{}
  if (-not (Test-Path $path)) { return $map }
  foreach ($line in Get-Content -LiteralPath $path) {
    if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
    $i = $line.IndexOf('=')
    $k = $line.Substring(0, $i).Trim()
    $v = $line.Substring($i + 1).Trim().Trim('"').Trim("'")
    $map[$k] = $v
  }
  return $map
}

$root = Split-Path -Parent $PSScriptRoot
if (-not $PSScriptRoot) { $root = (Get-Location).Path }
if ((Split-Path -Leaf $PSScriptRoot) -eq 'scripts') { $root = Split-Path -Parent $PSScriptRoot }

$testEnv = ReadDotEnv (Join-Path $root '.env.test')
$url = "https://$TEST_REF.supabase.co"
if ($url -match $PROD_REF) { Fail 'refused production url' }

$anon = $testEnv['NEXT_PUBLIC_SUPABASE_ANON_KEY']
if (-not $anon) { $anon = $testEnv['TEST_ANON_KEY'] }

$probe = "$PreviewBase".TrimEnd('/') + '/api/admin/final0743-preview-probe'

function HttpJson([string]$target, [hashtable]$headers) {
  $tmp = Join-Path $env:TEMP ('final0743-probe-' + [guid]::NewGuid().ToString('n') + '.txt')
  try {
    $arg = @('-sS', '-D', '-', '-o', $tmp, '-w', "`nHTTP_CODE=%{http_code}`n", $target)
    foreach ($k in $headers.Keys) {
      $arg = @('-H', "$k: $($headers[$k])") + $arg
    }
    $raw = & curl.exe @arg 2>&1 | Out-String
    $code = 0
    if ($raw -match 'HTTP_CODE=(\d+)') { $code = [int]$Matches[1] }
    $body = ''
    if (Test-Path $tmp) { $body = Get-Content -Raw -LiteralPath $tmp }
    return @{ code = $code; body = $body; headers = $raw }
  } finally {
    Remove-Item -Force $tmp -ErrorAction SilentlyContinue
  }
}

if ($As -eq 'none') {
  $r = HttpJson $probe @{}
  Write-Host ("unauth_http=" + $r.code)
  if ($r.headers -match 'vercel.com/sso-api') { Write-Host 'unauth_sso=PASS' }
  exit 0
}

$emailKey = if ($As -eq 'manager') { 'TEST_MANAGER_EMAIL' } else { 'TEST_ADMIN_EMAIL' }
$passKey = if ($As -eq 'manager') { 'TEST_MANAGER_PASSWORD' } else { 'TEST_ADMIN_PASSWORD' }
$email = $testEnv[$emailKey]
$pass = $testEnv[$passKey]
if (-not $email -or -not $pass) { Fail "missing $As creds in .env.test" }
if ($email -match $PROD_REF) { Fail 'email looks like production' }

$authBody = @{ email = $email; password = $pass } | ConvertTo-Json -Compress
$authTmp = Join-Path $env:TEMP ('final0743-auth-' + [guid]::NewGuid().ToString('n') + '.json')
try {
  $authRaw = & curl.exe -sS -X POST "$url/auth/v1/token?grant_type=password" `
    -H "apikey: $anon" -H 'Content-Type: application/json' --data $authBody
  $authRaw | Set-Content -LiteralPath $authTmp -Encoding utf8
  $auth = Get-Content -Raw -LiteralPath $authTmp | ConvertFrom-Json
} finally {
  Remove-Item -Force $authTmp -ErrorAction SilentlyContinue
}
if (-not $auth.access_token) { Fail 'test auth failed' }
$token = [string]$auth.access_token
# drop auth object
$auth = $null
$email = $null
$pass = $null
$anon = $null

$r = HttpJson $probe @{ Authorization = "Bearer $token" }
$token = $null
Write-Host ("role=$As http=" + $r.code)
if ($r.body -match '"email"|eyJ|"access_token"|vgfsbmmcsphmuweklvby\.supabase') {
  Fail 'response leaked sensitive text'
}
if ($r.body) {
  # print only keys/PASS FAIL
  try {
    $j = $r.body | ConvertFrom-Json
    foreach ($p in $j.PSObject.Properties) {
      $v = [string]$p.Value
      if ($v.Length -gt 40) { continue }
      Write-Host ($p.Name + '=' + $v)
    }
  } catch {
    Write-Host 'body_not_json'
  }
}
exit 0
