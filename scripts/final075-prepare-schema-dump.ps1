# Dump public schema-only from local verified post-07.3B.2 copy. No production connection.
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$DumpExe = 'C:\Program Files\PostgreSQL\17\bin\pg_dump.exe'
$Src = 'postgresql://postgres:postgres@127.0.0.1:54322/seller_app_final073b2_verify'
$OutDir = Join-Path $Root 'supabase\test\_generated'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$Raw = Join-Path $OutDir 'public_schema.raw.sql'
$Out = Join-Path $OutDir 'public_schema.sql'

& $DumpExe --dbname=$Src --schema-only --schema=public --no-owner --format=plain --file=$Raw
if ($LASTEXITCODE -ne 0) { throw 'pg_dump failed' }

$skipCreateSchema = $false
$buf = New-Object System.Collections.Generic.List[string]
Get-Content -LiteralPath $Raw -Encoding UTF8 | ForEach-Object {
  $line = $_
  if ($line -match '^\\restrict ' -or $line -match '^\\unrestrict ') { return }
  if ($line -eq 'CREATE SCHEMA public;') {
    $buf.Add('-- skipped: CREATE SCHEMA public; (exists on hosted and local)')
    $skipCreateSchema = $true
    return
  }
  $buf.Add($line)
}
if (-not $skipCreateSchema) { Write-Host 'WARN: CREATE SCHEMA public not found in dump' }
Set-Content -LiteralPath $Out -Value $buf -Encoding UTF8
Write-Host "Wrote $Out bytes=$((Get-Item $Out).Length)"
