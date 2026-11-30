# Compare public catalogs of two local DBs. No production.
param(
  [Parameter(Mandatory = $true)][string]$LeftDb,
  [Parameter(Mandatory = $true)][string]$RightDb
)
$ErrorActionPreference = 'Stop'
$Psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$Root = Split-Path $PSScriptRoot -Parent
$Keys = Join-Path $Root 'supabase\test\run_final075_catalog_keys.sql'
$UriBase = 'postgresql://postgres:postgres@127.0.0.1:54322/'

function Get-Snap([string]$db) {
  $raw = & $Psql ($UriBase + $db) -P pager=off -q -t -A -f $Keys
  if ($LASTEXITCODE -ne 0) { throw "snapshot failed $db" }
  $raw | Where-Object { $_ -and $_.Trim() -ne '' -and $_ -notmatch '^SET ' }
}

$left = @(Get-Snap $LeftDb)
$right = @(Get-Snap $RightDb)
$setL = [System.Collections.Generic.HashSet[string]]::new([string[]]$left)
$setR = [System.Collections.Generic.HashSet[string]]::new([string[]]$right)
$onlyLeft = $left | Where-Object { -not $setR.Contains($_) }
$onlyRight = $right | Where-Object { -not $setL.Contains($_) }

Write-Host "left=$LeftDb rows=$($left.Count)"
Write-Host "right=$RightDb rows=$($right.Count)"
Write-Host "only_left=$($onlyLeft.Count) only_right=$($onlyRight.Count)"
$onlyLeft | Select-Object -First 50 | ForEach-Object { Write-Host "L $_" }
$onlyRight | Select-Object -First 50 | ForEach-Object { Write-Host "R $_" }
if ($left.Count -lt 100) { throw "Refuse: snapshot too small left=$($left.Count) right=$($right.Count)" }
if ($onlyLeft.Count -gt 0 -or $onlyRight.Count -gt 0) {
  Write-Host 'CATALOG_DIFF'
  exit 2
}
Write-Host 'CATALOG_MATCH'
exit 0
