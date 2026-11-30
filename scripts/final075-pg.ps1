# Isolated Session-pooler pin for hosted TEST seller-app-test only.
# Pooler login is postgres.<ref>; inside PostgreSQL current_user is postgres — that is not identity.
$ErrorActionPreference = 'Stop'
$ExpectedProjectRef = 'vgfsbmmcsphmuweklvby'
$ExpectedPoolerHost = 'aws-1-ap-northeast-1.pooler.supabase.com'
$ExpectedPort = '5432'
$ExpectedDatabase = 'postgres'
$ExpectedUser = "postgres.$ExpectedProjectRef"
$ForbiddenRef = 'vkdoosnksmezigdrqsxx'
$ForbiddenPooler = 'aws-1-ap-northeast-2.pooler.supabase.com'
$DisabledPassFile = Join-Path $env:TEMP 'final075-pgpass-disabled'

$script:Final075LibpqNames = @(
  'PGHOST', 'PGHOSTADDR', 'PGPORT', 'PGDATABASE', 'PGUSER', 'PGPASSWORD', 'PGPASSFILE',
  'PGSERVICE', 'PGSERVICEFILE', 'PGSSLMODE', 'PGSSLCERT', 'PGSSLKEY', 'PGSSLROOTCERT', 'PGSSLCRL',
  'PGOPTIONS', 'PGAPPNAME', 'PGSYSCONFDIR', 'PGTARGETSESSIONATTRS', 'PGCHANNELBINDING',
  'PGCONNECT_TIMEOUT', 'PGCLIENTENCODING', 'PGREQUIREPEER', 'PGKRBSRVNAME', 'PGREALM',
  'PGSSLCOMPRESSION', 'PGSSLSNI', 'PGSCHEMA', 'PGDATABASEURL',
  'PROD_DB_URI', 'DATABASE_URL', 'POSTGRES_URL', 'POSTGRES_PRISMA_URL', 'POSTGRES_URL_NON_POOLING',
  'DIRECT_URL', 'SUPABASE_DB_URL', 'SUPABASE_DATABASE_URL', 'SUPABASE_CONNECTION_STRING',
  'PSQLRC', 'PSQL_HISTORY'
)

function Test-Final075ForbiddenText {
  param([string]$Text)
  if ([string]::IsNullOrEmpty($Text)) { return $false }
  return ($Text -match [regex]::Escape($ForbiddenRef)) -or ($Text -match [regex]::Escape($ForbiddenPooler))
}

function Assert-Final075NoProductionRefInEnv {
  foreach ($item in (Get-ChildItem Env:)) {
    if (Test-Final075ForbiddenText ([string]$item.Value)) {
      throw "Refuse: environment $($item.Name) mentions production target. FINAL-07.4.1 will not connect."
    }
    if ($item.Name -match '(?i)PROD_DB_URI|DATABASE_URL|POSTGRES_URL|DIRECT_URL|SUPABASE_DB') {
      throw "Refuse: $($item.Name) must not be set for hosted TEST scripts."
    }
  }
}

function Clear-Final075LibpqEnv {
  foreach ($k in $script:Final075LibpqNames) {
    Remove-Item "Env:$k" -ErrorAction SilentlyContinue
  }
  Remove-Item Env:SUPABASE_SERVICE_ROLE_KEY -ErrorAction SilentlyContinue
}

function Assert-Final075PinnedConnection {
  Assert-Final075NoProductionRefInEnv
  if ($env:PGHOSTADDR) {
    throw 'Refuse: PGHOSTADDR is set. Host must be the Tokyo TEST pooler hostname, not an IP override.'
  }
  if ($env:PGSERVICE -or $env:PGSERVICEFILE) {
    throw 'Refuse: PGSERVICE/PGSERVICEFILE must not be used.'
  }
  if ($env:PGPASSFILE -and $env:PGPASSFILE -ne $DisabledPassFile) {
    throw 'Refuse: PGPASSFILE must not be used.'
  }
  if ($env:PGHOST -ne $ExpectedPoolerHost) {
    throw "Refuse: PGHOST must be $ExpectedPoolerHost (got '$($env:PGHOST)')."
  }
  if ($env:PGPORT -ne $ExpectedPort) {
    throw "Refuse: PGPORT must be $ExpectedPort (got '$($env:PGPORT)')."
  }
  if ($env:PGUSER -ne $ExpectedUser) {
    throw "Refuse: PGUSER must be $ExpectedUser (got '$($env:PGUSER)')."
  }
  if ($env:PGDATABASE -ne $ExpectedDatabase) {
    throw "Refuse: PGDATABASE must be $ExpectedDatabase (got '$($env:PGDATABASE)')."
  }
  if ($env:PGSSLMODE -ne 'require') {
    throw "Refuse: PGSSLMODE must be require (got '$($env:PGSSLMODE)')."
  }
  if ((Test-Final075ForbiddenText $env:PGHOST) -or (Test-Final075ForbiddenText $env:PGUSER)) {
    throw "Refuse: production project $ForbiddenRef is forbidden."
  }
  if ($ExpectedUser -notlike "*$ExpectedProjectRef") {
    throw 'Refuse: internal pin user does not contain TEST project ref.'
  }
  if ($ExpectedPoolerHost -eq $ForbiddenPooler -or $ExpectedPoolerHost -match 'northeast-2') {
    throw 'Refuse: internal pin host is not TEST Tokyo pooler.'
  }
}

# Back-compat name used by preflight/apply/verify/seed-auth
function Assert-Final075TestTarget {
  Assert-Final075PinnedConnection
}

# Grant-patch identity line: db|absent|true|N or db|present|true|N. Exact field equality only.
function Convert-Final075GrantPatchPreflight {
  param([Parameter(Mandatory = $true)]$Raw)
  $text = [string]$Raw
  $line = ''
  foreach ($part in ($text -split '[\r\n]+')) {
    $trim = $part.Trim()
    if ($trim.Length -gt 0) { $line = $trim }
  }
  if ($line.Length -eq 0) {
    throw 'Refuse: grant-patch preflight empty'
  }
  $fields = $line.Split('|')
  if ($fields.Length -ne 4) {
    throw 'Refuse: grant-patch preflight format invalid'
  }
  $db = $fields[0]
  $lock = $fields[1]
  $profilesSel = $fields[2]
  $selCount = $fields[3]
  if ([string]::IsNullOrWhiteSpace($db) -or [string]::IsNullOrWhiteSpace($lock) -or [string]::IsNullOrWhiteSpace($profilesSel) -or [string]::IsNullOrWhiteSpace($selCount)) {
    throw 'Refuse: grant-patch preflight format invalid'
  }
  if ($selCount -notmatch '^[0-9]+$') {
    throw 'Refuse: grant-patch preflight format invalid'
  }
  return [pscustomobject]@{
    Database            = $db
    MaintenanceLock     = $lock
    ProfilesSelect      = $profilesSel
    AuthenticatedSelect = [int]$selCount
  }
}

function Assert-Final075GrantPatchPreflight {
  param([Parameter(Mandatory = $true)]$Raw)
  $parsed = Convert-Final075GrantPatchPreflight -Raw $Raw
  if ($parsed.MaintenanceLock -eq 'present') {
    throw 'Refuse: maintenance lock table present'
  }
  if ($parsed.MaintenanceLock -ne 'absent') {
    throw 'Refuse: grant-patch preflight lock field unknown'
  }
  if ($parsed.ProfilesSelect -eq 'false') {
    throw 'Refuse: authenticated SELECT on profiles is false'
  }
  if ($parsed.ProfilesSelect -ne 'true') {
    throw 'Refuse: grant-patch preflight profiles_select field unknown'
  }
  return $parsed
}

function Get-Final075PsqlConnectArgs {
  Assert-Final075PinnedConnection
  $connectArgs = @(
    '--no-psqlrc',
    '--no-password',
    '-P', 'pager=off',
    '--host', $ExpectedPoolerHost,
    '--port', $ExpectedPort,
    '--username', $ExpectedUser,
    '--dbname', $ExpectedDatabase
  )
  $hostVal = $connectArgs[[array]::IndexOf($connectArgs, '--host') + 1]
  $portVal = $connectArgs[[array]::IndexOf($connectArgs, '--port') + 1]
  $userVal = $connectArgs[[array]::IndexOf($connectArgs, '--username') + 1]
  $dbVal = $connectArgs[[array]::IndexOf($connectArgs, '--dbname') + 1]
  if ($hostVal -ne $ExpectedPoolerHost -or $portVal -ne $ExpectedPort -or $userVal -ne $ExpectedUser -or $dbVal -ne $ExpectedDatabase) {
    throw 'Refuse: psql connect args drifted from TEST pin.'
  }
  if ($hostVal -eq $ForbiddenPooler -or (Test-Final075ForbiddenText ($connectArgs -join ' '))) {
    throw 'Refuse: psql connect args mention production.'
  }
  return ,$connectArgs
}

function Set-Final075TestEnv {
  try {
    Set-PSReadLineOption -AddToHistoryHandler {
      param($line)
      if ($line -match '(?i)PROD_DB_URI|PGPASSWORD|postgres\.vgfsb|postgres\.vkdoo|SecureString|Read-Host') { return $false }
      return $true
    } | Out-Null
  } catch { }

  Assert-Final075NoProductionRefInEnv

  $reuse = $false
  if ($env:PGPASSWORD -and $env:PGHOST -eq $ExpectedPoolerHost -and $env:PGPORT -eq $ExpectedPort -and $env:PGUSER -eq $ExpectedUser -and $env:PGDATABASE -eq $ExpectedDatabase) {
    $reuse = $true
    Write-Host 'Using existing TEST session PGPASSWORD (not printed).'
  }
  $savedPassword = $null
  if ($reuse) { $savedPassword = $env:PGPASSWORD }

  Clear-Final075LibpqEnv

  if ($reuse -and $savedPassword) {
    $env:PGPASSWORD = $savedPassword
  } else {
    Write-Host 'Hosted TEST Session pooler (seller-app-test / vgfsbmmcsphmuweklvby). Password is hidden and not saved.'
    $sec = Read-Host 'TEST Postgres password' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) | Out-Null }
    if ([string]::IsNullOrWhiteSpace($plain)) { throw 'Empty password' }
    $env:PGPASSWORD = $plain
    $plain = $null
    $sec = $null
  }
  $savedPassword = $null

  $env:PGHOST = $ExpectedPoolerHost
  $env:PGPORT = $ExpectedPort
  $env:PGUSER = $ExpectedUser
  $env:PGDATABASE = $ExpectedDatabase
  $env:PGSSLMODE = 'require'
  $env:PGPASSFILE = $DisabledPassFile
  $env:PAGER = ''
  Remove-Item Env:PSQL_PAGER -ErrorAction SilentlyContinue
  Assert-Final075PinnedConnection
}

function Clear-Final075TestEnv {
  Clear-Final075LibpqEnv
}

function Get-Final075Psql {
  $psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
  if (-not (Test-Path $psql)) { throw "psql not found: $psql" }
  return $psql
}

function Get-Final075PsqlRowPack {
  param(
    $Raw,
    [Parameter(Mandatory = $true)][string]$Label
  )
  if ($null -eq $Raw) {
    throw "${Label}: psql stdout is empty"
  }
  $acc = [System.Collections.Generic.List[string]]::new()
  $seq = @($Raw)
  if ($seq.Count -eq 1 -and $seq[0] -is [System.Array] -and -not ($seq[0] -is [string])) {
    throw "${Label}: nested array in psql stdout ($($seq[0].Length) items). Refusing collapsed multi-row."
  }
  foreach ($item in $seq) {
    if ($null -eq $item) { continue }
    if ($item -is [System.Array] -and -not ($item -is [string])) {
      throw "${Label}: nested array element in psql stdout ($($item.Length) items). Refusing collapsed multi-row."
    }
    $s = ([string]$item).Trim()
    if ($s -eq '') { continue }
    $acc.Add($s)
  }
  $rows = New-Object string[] $acc.Count
  for ($i = 0; $i -lt $acc.Count; $i++) { $rows[$i] = $acc[$i] }
  # PSCustomObject (not Hashtable): Hashtables enumerate in the pipeline and collapse.
  return [pscustomobject]@{
    Label    = $Label
    RowCount = $acc.Count
    Rows     = $rows
  }
}

function Convert-Final075SingleInteger {
  param(
    $Raw,
    [Parameter(Mandatory = $true)][string]$Label
  )
  $pack = Get-Final075PsqlRowPack -Raw $Raw -Label $Label
  if ($pack.RowCount -ne 1) {
    throw "${Label}: expected exactly 1 integer row, got $($pack.RowCount) ($($pack.Rows -join ' | '))"
  }
  if ($pack.Rows[0] -notmatch '^[0-9]+$') {
    throw "${Label}: not a non-negative integer: '$($pack.Rows[0])'"
  }
  return [int]$pack.Rows[0]
}

function Convert-Final075SingleText {
  param(
    $Raw,
    [Parameter(Mandatory = $true)][string]$Label
  )
  $pack = Get-Final075PsqlRowPack -Raw $Raw -Label $Label
  if ($pack.RowCount -ne 1) {
    throw "${Label}: expected exactly 1 text row, got $($pack.RowCount) ($($pack.Rows -join ' | '))"
  }
  return [string]$pack.Rows[0]
}

function Assert-Final075FnKeyRows {
  param(
    [Parameter(Mandatory = $true)]$Pack
  )
  if ($Pack.RowCount -ne $Pack.Rows.Length) {
    throw "$($Pack.Label): RowCount $($Pack.RowCount) != Rows.Length $($Pack.Rows.Length)"
  }
  if ($Pack.RowCount -lt 1) {
    throw "$($Pack.Label): empty function list"
  }
  for ($i = 0; $i -lt $Pack.RowCount; $i++) {
    $row = $Pack.Rows[$i]
    if ($row -notmatch '^[A-Za-z_][A-Za-z0-9_]*\/[0-9]+$') {
      throw "$($Pack.Label): invalid fn key at index $i : '$row'"
    }
  }
}

function Invoke-Final075LocalTuples {
  param(
    [Parameter(Mandatory = $true)][string]$Uri,
    [Parameter(Mandatory = $true)][string]$Sql,
    [Parameter(Mandatory = $true)][string]$Label
  )
  $psql = Get-Final075Psql
  $raw = & $psql $Uri -P pager=off -q -t -A --set ON_ERROR_STOP=1 -c $Sql
  $code = $LASTEXITCODE
  if ($code -ne 0) { throw "${Label}: psql exit=$code" }
  return $raw
}

function Test-Final075RlsAutoEnableFingerprint {
  param([string]$Line)
  return [bool]($Line -ceq 'event_trigger|secdef')
}

function Complete-Final075CloseVerify {
  param(
    [Parameter(Mandatory = $true)]$EtalonPack,
    [Parameter(Mandatory = $true)]$TargetPack,
    [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Fingerprint,
    [Parameter(Mandatory = $true)][int]$EventTriggerCount,
    [Parameter(Mandatory = $true)][int]$Trunc,
    [Parameter(Mandatory = $true)][int]$Refs,
    [Parameter(Mandatory = $true)][int]$Trg,
    [Parameter(Mandatory = $true)][int]$Sel,
    [Parameter(Mandatory = $true)][int]$Anon,
    [Parameter(Mandatory = $true)][int]$Exec,
    [int]$ExpectedEtalonCount = 300
  )
  $reasons = [System.Collections.Generic.List[string]]::new()
  Assert-Final075FnKeyRows -Pack $EtalonPack
  Assert-Final075FnKeyRows -Pack $TargetPack
  if ($EtalonPack.RowCount -ne $ExpectedEtalonCount) {
    $reasons.Add("etalon_fns=$($EtalonPack.RowCount) expected $ExpectedEtalonCount (parser collapse?)")
  }
  $setL = [System.Collections.Generic.HashSet[string]]::new([string[]]$EtalonPack.Rows)
  $setH = [System.Collections.Generic.HashSet[string]]::new([string[]]$TargetPack.Rows)
  if ($setL.Count -ne $EtalonPack.RowCount) { $reasons.Add('etalon fn keys are not unique') }
  if ($setH.Count -ne $TargetPack.RowCount) { $reasons.Add('target fn keys are not unique') }
  $onlyLocal = [System.Collections.Generic.List[string]]::new()
  $onlyHost = [System.Collections.Generic.List[string]]::new()
  foreach ($k in $EtalonPack.Rows) { if (-not $setH.Contains($k)) { $onlyLocal.Add($k) } }
  foreach ($k in $TargetPack.Rows) { if (-not $setL.Contains($k)) { $onlyHost.Add($k) } }
  if ($onlyLocal.Count -gt 0) {
    $reasons.Add("missing vs etalon ($($onlyLocal.Count)): $($onlyLocal[0])")
  }
  if ($onlyHost.Count -ne 1 -or $onlyHost[0] -cne 'rls_auto_enable/0') {
    $reasons.Add("only_hosted must be exactly rls_auto_enable/0 (count=$($onlyHost.Count) first=$($onlyHost[0]))")
  }
  if (-not (Test-Final075RlsAutoEnableFingerprint $Fingerprint)) {
    $reasons.Add("rls_auto_enable fingerprint mismatch ($Fingerprint)")
  }
  if ($EventTriggerCount -ne 1) {
    $reasons.Add("rls_auto_enable ddl_command_end count=$EventTriggerCount expected 1")
  }
  if ($Trunc -ne 0 -or $Refs -ne 0 -or $Trg -ne 0) {
    $reasons.Add("authenticated TRUNCATE/REFERENCES/TRIGGER = $Trunc/$Refs/$Trg")
  }
  if ($Sel -ne 6) { $reasons.Add("authenticated SELECT=$Sel expected 6") }
  if ($Anon -ne 0) { $reasons.Add("anon table privs=$Anon") }
  if ($Exec -lt 68) { $reasons.Add("exec_authenticated=$Exec expected >=68") }
  return [pscustomobject]@{
    Pass          = ($reasons.Count -eq 0)
    Reasons       = $reasons.ToArray()
    OnlyEtalon    = $onlyLocal.ToArray()
    OnlyTarget    = $onlyHost.ToArray()
    EtalonCount   = $EtalonPack.RowCount
    TargetCount   = $TargetPack.RowCount
  }
}

function Invoke-Final075SqlFile {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [switch]$ReadOnly
  )
  if (-not (Test-Path $Path)) { throw "SQL file missing: $Path" }
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  $args = $conn + @('--set', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose', '-f', $Path)
  if ($ReadOnly) {
    $env:PGOPTIONS = '--default-transaction-read-only=on'
  }
  try {
    & $psql @args
    if ($LASTEXITCODE -ne 0) { throw "psql failed exit=$LASTEXITCODE file=$Path" }
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
}

function Invoke-Final075Sql {
  param(
    [Parameter(Mandatory = $true)][string]$Sql,
    [switch]$ReadOnly,
    [switch]$TuplesOnly
  )
  if ($Sql -match '(?i)vkdoosnksmezigdrqsxx') {
    throw 'Refuse: SQL mentions production project ref.'
  }
  $psql = Get-Final075Psql
  $conn = Get-Final075PsqlConnectArgs
  $args = @($conn) + @('--set', 'ON_ERROR_STOP=1')
  if ($TuplesOnly) {
    $args += @('-q', '-t', '-A')
  } else {
    $args += @('-v', 'VERBOSITY=verbose')
  }
  $args += @('-c', $Sql)
  if ($ReadOnly) {
    $env:PGOPTIONS = '--default-transaction-read-only=on'
  }
  try {
    $out = & $psql @args
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw "psql failed exit=$code" }
    return $out
  } finally {
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
  }
}
