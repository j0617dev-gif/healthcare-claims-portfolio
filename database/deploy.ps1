<#
.SYNOPSIS
    Creates (or rebuilds) the HealthcareClaims database from the scripts in this folder.

.DESCRIPTION
    Runs, in order:
      1. schema\*.sql             tables, types, views, functions
      2. stored-procedures\*.sql  CREATE OR ALTER, safe to rerun
      3. security\*.sql           least-privilege roles (EXECUTE on procedures only)
      4. seed-data\*.sql          reference data + synthetic data generator
      5. indexes\*.sql            nonclustered indexes, built after the bulk load

    Uses sqlcmd (go-sqlcmd or the ODBC sqlcmd). Authentication:
      * Windows authentication by default.
      * SQL authentication when -SqlUser is given. The password is read from the
        SQLCMDPASSWORD environment variable, so it never appears on a command line
        or in source control.

.EXAMPLE
    .\deploy.ps1 -Recreate
    .\deploy.ps1 -ServerInstance "localhost,14333" -SqlUser sa -Recreate      # Docker; set $env:SQLCMDPASSWORD first
    .\deploy.ps1 -ProceduresOnly                                              # redeploy procedures and grants only
    .\deploy.ps1 -Recreate -ClaimCount 5000                                   # small data set for tests
#>
[CmdletBinding()]
param(
    [string] $ServerInstance = 'localhost',
    [string] $Database = 'HealthcareClaims',
    [string] $SqlUser,
    [switch] $Recreate,
    [switch] $ProceduresOnly,
    [switch] $SkipSyntheticData,
    [int]    $ClaimCount = 100000,
    [int]    $PatientCount = 25000,
    [int]    $ProviderCount = 200,
    [string] $DataEndDate = '2026-11-30',
    [string] $SqlcmdPath,
    [bool]   $TrustServerCertificate = $true
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

if ($Database -notmatch '^[A-Za-z][A-Za-z0-9_]{0,63}$') {
    throw "Database name '$Database' must start with a letter and contain only letters, digits and underscores."
}

# ---- locate sqlcmd ----------------------------------------------------------
if (-not $SqlcmdPath) {
    $cmd = Get-Command sqlcmd -ErrorAction SilentlyContinue
    if ($cmd) { $SqlcmdPath = $cmd.Source }
    elseif ($env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Programs\go-sqlcmd\sqlcmd.exe'))) {
        $SqlcmdPath = Join-Path $env:LOCALAPPDATA 'Programs\go-sqlcmd\sqlcmd.exe'
    }
    else { throw 'sqlcmd was not found. Install it (winget install Microsoft.Sqlcmd) or pass -SqlcmdPath.' }
}

$connectionArgs = @('-S', $ServerInstance, '-b', '-I')
if ($TrustServerCertificate) { $connectionArgs += '-C' }
if ($SqlUser) {
    if (-not $env:SQLCMDPASSWORD) { throw 'Set the SQLCMDPASSWORD environment variable when using -SqlUser.' }
    $connectionArgs += @('-U', $SqlUser)      # sqlcmd reads the password from SQLCMDPASSWORD
}
else {
    $connectionArgs += '-E'
}

$variables = @(
    '-v', "DatabaseName=$Database",
    '-v', "ClaimCount=$ClaimCount",
    '-v', "PatientCount=$PatientCount",
    '-v', "ProviderCount=$ProviderCount",
    '-v', "DataEndDate=$DataEndDate"
)

function Invoke-SqlFile {
    param([string] $File, [string] $TargetDatabase)
    $relative = $File.Substring($root.Length + 1)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Write-Host ("  {0,-62}" -f $relative) -NoNewline
    $output = & $SqlcmdPath @connectionArgs -d $TargetDatabase @variables -i $File 2>&1
    $exitCode = $LASTEXITCODE
    $timer.Stop()
    if ($exitCode -ne 0) {
        Write-Host 'FAILED' -ForegroundColor Red
        $output | ForEach-Object { Write-Host "    $_" }
        throw "Script failed: $relative (exit code $exitCode)"
    }
    Write-Host ("ok  {0,7:n1}s" -f $timer.Elapsed.TotalSeconds) -ForegroundColor Green
    $output | Where-Object { "$_".Trim() } | ForEach-Object { Write-Verbose "    $_" }
    return $output
}

function Invoke-SqlQuery {
    param([string] $Query, [string] $TargetDatabase = 'master')
    $result = & $SqlcmdPath @connectionArgs -d $TargetDatabase -h -1 -W -Q "SET NOCOUNT ON; $Query" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Query failed: $result" }
    return ($result | Where-Object { "$_".Trim() }) -join "`n"
}

$totalTimer = [Diagnostics.Stopwatch]::StartNew()
Write-Host "Target: $ServerInstance / $Database" -ForegroundColor Cyan

$exists = (Invoke-SqlQuery "SELECT CASE WHEN DB_ID(N'$Database') IS NULL THEN 0 ELSE 1 END;") -eq '1'

if ($ProceduresOnly) {
    if (-not $exists) { throw "Database $Database does not exist. Run without -ProceduresOnly first." }
    Write-Host 'Redeploying stored procedures and grants...' -ForegroundColor Cyan
    Get-ChildItem (Join-Path $root 'stored-procedures') -Filter *.sql | Sort-Object Name |
        ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }
    Get-ChildItem (Join-Path $root 'security') -Filter *.sql | Sort-Object Name |
        ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }
    Write-Host ("Done in {0:n1}s." -f $totalTimer.Elapsed.TotalSeconds) -ForegroundColor Cyan
    return
}

if ($exists -and -not $Recreate) {
    throw "Database $Database already exists. Use -Recreate to drop and rebuild it, or -ProceduresOnly to redeploy procedures."
}

if ($exists -and $Recreate) {
    Write-Host "Dropping existing database $Database..." -ForegroundColor Yellow
    Invoke-SqlQuery "ALTER DATABASE [$Database] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$Database];" | Out-Null
}

Write-Host 'Schema' -ForegroundColor Cyan
$schemaFiles = Get-ChildItem (Join-Path $root 'schema') -Filter *.sql | Sort-Object Name
Invoke-SqlFile $schemaFiles[0].FullName 'master' | Out-Null         # 001_create_database.sql
$schemaFiles | Select-Object -Skip 1 | ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }

Write-Host 'Stored procedures' -ForegroundColor Cyan
Get-ChildItem (Join-Path $root 'stored-procedures') -Filter *.sql | Sort-Object Name |
    ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }

Write-Host 'Security' -ForegroundColor Cyan
Get-ChildItem (Join-Path $root 'security') -Filter *.sql | Sort-Object Name |
    ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }

Write-Host 'Seed data' -ForegroundColor Cyan
Get-ChildItem (Join-Path $root 'seed-data') -Filter *.sql | Sort-Object Name | ForEach-Object {
    if ($SkipSyntheticData -and $_.Name -like '*synthetic*') { Write-Host "  (skipped $($_.Name))"; return }
    $out = Invoke-SqlFile $_.FullName $Database
    if ($_.Name -like '*synthetic*') { $out | Where-Object { "$_".Trim() } | ForEach-Object { Write-Host "    $_" } }
}

Write-Host 'Indexes' -ForegroundColor Cyan
Get-ChildItem (Join-Path $root 'indexes') -Filter *.sql | Sort-Object Name |
    ForEach-Object { Invoke-SqlFile $_.FullName $Database | Out-Null }

Write-Host ("Database deployed in {0:n1}s." -f $totalTimer.Elapsed.TotalSeconds) -ForegroundColor Cyan
