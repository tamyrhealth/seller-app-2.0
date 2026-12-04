# Local-only scan of cleanup SQL with the hosted PowerShell guards. No hosted connect.
param([string]$Confirm = '')
$ErrorActionPreference = 'Stop'
if ($Confirm -ne 'PREFLIGHT-CLEANUP-SQL-ONLY') {
  throw 'Refuse: pass -Confirm PREFLIGHT-CLEANUP-SQL-ONLY'
}

. "$PSScriptRoot\final075-cleanup-sql-guards.ps1"
$Root = Split-Path $PSScriptRoot -Parent
$sqlPath = Join-Path $Root 'supabase\test\run_final075_hosted_ops_cleanup.sql'
$text = Get-Content -LiteralPath $sqlPath -Raw

Assert-Final075CleanupSqlText $text
Write-Host 'PREFLIGHT_REAL_SQL_OK'

$cases = @(
  @{ Name = 'DROP TABLE stmt'; Needle = "`nDROP TABLE public.orders;`n"; Pattern = '(?i)DROP\s+TABLE' },
  @{ Name = 'DROP SCHEMA stmt'; Needle = "`nDROP SCHEMA public CASCADE;`n"; Pattern = '(?i)DROP\s+SCHEMA' },
  @{ Name = 'comment DROP schema'; Needle = "`n-- Does not DROP schema/functions`n"; Pattern = '(?i)DROP\s+SCHEMA' },
  @{ Name = 'TRUNCATE'; Needle = "`nTRUNCATE public.orders;`n"; Pattern = '(?i)\bTRUNCATE\b' },
  @{ Name = 'event trigger'; Needle = "`nCREATE EVENT TRIGGER t ON ddl_command_end EXECUTE FUNCTION f();`n"; Pattern = '(?i)CREATE\s+EVENT\s+TRIGGER' },
  @{ Name = 'production ref'; Needle = "`nvkdoosnksmezigdrqsxx`n"; Pattern = 'vkdoosnksmezigdrqsxx' },
  @{ Name = 'wac_activation.sql'; Needle = "`n-- then wac_activation.sql`n"; Pattern = '(?i)wac_activation\.sql' }
)

foreach ($c in $cases) {
  $failed = $false
  try {
    Assert-Final075CleanupSqlText ($text + $c.Needle)
  } catch {
    $failed = $true
    $msg = [string]$_.Exception.Message
    if ($msg -notlike "*$($c.Pattern)*") {
      throw "negative $($c.Name) threw unexpected: $msg"
    }
  }
  if (-not $failed) { throw "negative $($c.Name) did not refuse" }
  Write-Host ("PREFLIGHT_NEGATIVE_OK " + $c.Name)
}

$noTx = ($text -replace '(?i)\bBEGIN\s*;','') 
$noTxFailed = $false
try { Assert-Final075CleanupSqlText $noTx } catch { $noTxFailed = $true }
if (-not $noTxFailed) { throw 'negative missing BEGIN did not refuse' }
Write-Host 'PREFLIGHT_NEGATIVE_OK missing BEGIN'

Write-Host 'PREFLIGHT_ALL_OK'
