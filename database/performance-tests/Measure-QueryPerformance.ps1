<#
.SYNOPSIS
    Measures baseline vs optimized queries: logical reads, CPU time, elapsed time
    and actual execution plans.

.DESCRIPTION
    For every test case the script:
      0. marks the procedures under test for recompilation (sp_recompile), so each
         case starts with a plan compiled for its own parameters, then runs the
         case's optional Prepare step (used to reproduce parameter sniffing);
      1. runs the query once to warm the cache and compile the plan;
      2. runs it -Iterations more times and records, for each run:
           - logical reads  : summed from SET STATISTICS IO messages
           - session reads  : logical_reads delta in sys.dm_exec_sessions. Unlike
                              STATISTICS IO this includes reads made inside scalar UDFs.
           - CPU time (ms)  : the session's cpu_time delta in sys.dm_exec_sessions
           - elapsed (ms)   : wall clock around execute + reading every row
      3. runs it once more with SET STATISTICS XML ON and saves the actual
         execution plan(s) as .sqlplan files (open them in SSMS).
    Results are written to results\<timestamp>\ as results.md and results.json,
    together with the SQL Server version, hardware and table row counts, so
    numbers are never shown without their environment.

    Requires database\performance-tests\01_create_baseline_objects.sql to be
    deployed (this script deploys it if -DeployBaselineObjects is given).

.EXAMPLE
    .\Measure-QueryPerformance.ps1 -DeployBaselineObjects
    .\Measure-QueryPerformance.ps1 -Iterations 10 -ColdCache   # dev servers only: clears the buffer pool before every run
#>
[CmdletBinding()]
param(
    [string] $ServerInstance = 'localhost',
    [string] $Database = 'HealthcareClaims',
    [string] $SqlUser,                       # SQL authentication; password from $env:SQLCMDPASSWORD
    [int]    $Iterations = 5,
    [switch] $ColdCache,
    [switch] $DeployBaselineObjects,
    [string] $OutputDir = (Join-Path $PSScriptRoot 'results')
)

$ErrorActionPreference = 'Stop'

# ---- test cases -------------------------------------------------------------
# Each case has a Baseline and an Optimized query that answer the same question.
$cases = @(
    @{ Name = 'Claim search: payer + status, sorted by balance'
       Baseline  = "EXEC perf.usp_Claims_Search_Baseline @PayerId = 5, @StatusCode = 'Denied', @SortColumn = 'BalanceAmount', @SortDirection = 'DESC';"
       Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @PayerId = 5, @StatusCode = 'Denied', @SortColumn = 'BalanceAmount', @SortDirection = 'DESC', @TotalCount = @t OUTPUT;" }
    @{ Name = 'Claim search: exact claim number'
       Baseline  = "EXEC perf.usp_Claims_Search_Baseline @ClaimNumber = 'CLM000054321';"
       Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @ClaimNumber = 'CLM000054321', @TotalCount = @t OUTPUT;" }
    @{ Name = 'Claim search: patient last name (contains vs starts-with)'
       Baseline  = "EXEC perf.usp_Claims_Search_Baseline @PatientSearch = N'Nguyen';"
       Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @PatientSearch = N'Nguyen', @TotalCount = @t OUTPUT;" }
    @{ Name = 'Claim search: no filters, newest first, first page'
       Baseline  = "EXEC perf.usp_Claims_Search_Baseline;"
       Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @TotalCount = @t OUTPUT;" }
    @{ Name = 'Claim aging as of 2026-06-30 (scalar UDF vs set-based)'
       Baseline  = "EXEC perf.usp_Report_ClaimAging_Baseline @AsOfDate = '2026-06-30';"
       Optimized = "EXEC dbo.usp_Report_ClaimAging @AsOfDate = '2026-06-30';" }
    @{ Name = 'Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset)'
       Baseline  = @"
SELECT c.ClaimId, c.ClaimNumber, c.ServiceFromDate, c.StatusCode, c.BalanceAmount
FROM dbo.Claims AS c
ORDER BY c.ServiceFromDate DESC, c.ClaimId DESC
OFFSET 60000 ROWS FETCH NEXT 25 ROWS ONLY;
"@
       Optimized = @"
DECLARE @LastDate date = '2025-02-28', @LastClaimId int = 2147483647;  -- last row of the previous page
SELECT TOP (25) c.ClaimId, c.ClaimNumber, c.ServiceFromDate, c.StatusCode, c.BalanceAmount
FROM dbo.Claims AS c
WHERE c.ServiceFromDate < @LastDate OR (c.ServiceFromDate = @LastDate AND c.ClaimId < @LastClaimId)
ORDER BY c.ServiceFromDate DESC, c.ClaimId DESC;
"@ }
    @{ Name = 'Parameter sniffing: claim-number search reusing a plan compiled for a payer search'
       Prepare   = @{ Baseline  = "EXEC perf.usp_Claims_Search_Baseline @PayerId = 5, @StatusCode = 'Denied';"
                     Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @PayerId = 5, @StatusCode = 'Denied', @TotalCount = @t OUTPUT;" }
       Baseline  = "EXEC perf.usp_Claims_Search_Baseline @ClaimNumber = 'CLM000054321';"
       Optimized = "DECLARE @t int; EXEC dbo.usp_Claims_Search @ClaimNumber = 'CLM000054321', @TotalCount = @t OUTPUT;" }
    @{ Name = 'Charges for one month (YEAR()/MONTH() vs date range)'
       Baseline  = "SELECT COUNT(*) AS Claims, SUM(TotalCharge) AS Charges FROM dbo.Claims WHERE YEAR(SubmittedDate) = 2025 AND MONTH(SubmittedDate) = 6;"
       Optimized = "SELECT COUNT(*) AS Claims, SUM(TotalCharge) AS Charges FROM dbo.Claims WHERE SubmittedDate >= '2025-06-01' AND SubmittedDate < '2025-07-01';" }
    @{ Name = 'Claim aging as of 2026-06-30 (scalar UDF inlined by SQL Server vs set-based)'
       Baseline  = "EXEC perf.usp_Report_ClaimAging_InlinedUdf @AsOfDate = '2026-06-30';"
       Optimized = "EXEC dbo.usp_Report_ClaimAging @AsOfDate = '2026-06-30';" }
)

# Clears cached plans of the procedures under test before every case (development servers only).
$resetSql = @"
EXEC sys.sp_recompile N'perf.usp_Claims_Search_Baseline';
EXEC sys.sp_recompile N'perf.usp_Report_ClaimAging_Baseline';
EXEC sys.sp_recompile N'perf.usp_Report_ClaimAging_InlinedUdf';
EXEC sys.sp_recompile N'dbo.usp_Claims_Search';
EXEC sys.sp_recompile N'dbo.usp_Report_ClaimAging';
"@

# ---- connection -------------------------------------------------------------
$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder['Data Source'] = $ServerInstance
$builder['Initial Catalog'] = $Database
$builder['Application Name'] = 'HealthcareClaims.PerformanceTests'
$builder['TrustServerCertificate'] = $true
$builder['Encrypt'] = $true
if ($SqlUser) {
    if (-not $env:SQLCMDPASSWORD) { throw 'Set $env:SQLCMDPASSWORD when using -SqlUser.' }
    $builder['User ID'] = $SqlUser
    $builder['Password'] = $env:SQLCMDPASSWORD
} else {
    $builder['Integrated Security'] = $true
}

$connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString
$messages = New-Object System.Collections.Generic.List[string]
$connection.add_InfoMessage({ param($sender, $e) foreach ($err in $e.Errors) { $messages.Add($err.Message) } })
$connection.Open()

function Invoke-NonQuery([string] $sql) {
    $cmd = $connection.CreateCommand(); $cmd.CommandTimeout = 600; $cmd.CommandText = $sql
    [void] $cmd.ExecuteNonQuery()
}
function Get-Scalar([string] $sql) {
    $cmd = $connection.CreateCommand(); $cmd.CommandTimeout = 600; $cmd.CommandText = $sql
    return $cmd.ExecuteScalar()
}
function Get-Rows([string] $sql) {
    $cmd = $connection.CreateCommand(); $cmd.CommandTimeout = 600; $cmd.CommandText = $sql
    $table = New-Object System.Data.DataTable
    $reader = $cmd.ExecuteReader(); $table.Load($reader); $reader.Close()
    return ,$table
}

if ($DeployBaselineObjects) {
    $script = Get-Content (Join-Path $PSScriptRoot '01_create_baseline_objects.sql') -Raw
    foreach ($batch in ($script -split '(?im)^\s*GO\s*$')) { if ($batch.Trim()) { Invoke-NonQuery $batch } }
    Write-Host 'Baseline objects deployed.' -ForegroundColor Green
}

# Runs one query; returns logical reads, CPU ms, elapsed ms, and plan XML when requested.
function Measure-Query([string] $sql, [bool] $capturePlan) {
    if ($ColdCache) { Invoke-NonQuery 'CHECKPOINT; DBCC DROPCLEANBUFFERS WITH NO_INFOMSGS;' }
    $before = Get-Rows 'SELECT cpu_time, logical_reads FROM sys.dm_exec_sessions WHERE session_id = @@SPID;'
    Invoke-NonQuery ('SET STATISTICS IO ON;' + ($(if ($capturePlan) { ' SET STATISTICS XML ON;' } else { '' })))
    $messages.Clear()
    $plans = New-Object System.Collections.Generic.List[string]

    $cmd = $connection.CreateCommand(); $cmd.CommandTimeout = 600; $cmd.CommandText = $sql
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $reader = $cmd.ExecuteReader()
    do {
        $isPlan = $reader.FieldCount -eq 1 -and $reader.GetName(0) -like '*XML Showplan*'
        while ($reader.Read()) { if ($isPlan) { $plans.Add($reader.GetString(0)) } }
    } while ($reader.NextResult())
    $reader.Close()
    $watch.Stop()

    Invoke-NonQuery 'SET STATISTICS IO OFF; SET STATISTICS XML OFF;'
    $after = Get-Rows 'SELECT cpu_time, logical_reads FROM sys.dm_exec_sessions WHERE session_id = @@SPID;'

    $reads = 0
    foreach ($m in $messages) {
        foreach ($match in [regex]::Matches($m, 'logical reads (\d+)')) { $reads += [long]$match.Groups[1].Value }
    }
    [pscustomobject]@{ LogicalReads = $reads
                       SessionReads = [long]$after.Rows[0].logical_reads - [long]$before.Rows[0].logical_reads
                       CpuMs = [long]$after.Rows[0].cpu_time - [long]$before.Rows[0].cpu_time
                       ElapsedMs = $watch.Elapsed.TotalMilliseconds; Plans = $plans }
}

function Get-Median([double[]] $values) {
    $sorted = $values | Sort-Object
    $mid = [math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$mid] } else { return ($sorted[$mid - 1] + $sorted[$mid]) / 2 }
}

# ---- environment ----------------------------------------------------------
$runId = Get-Date -Format 'yyyyMMdd-HHmmss'
$runDir = Join-Path $OutputDir $runId
New-Item -ItemType Directory -Force (Join-Path $runDir 'plans') | Out-Null

$env = Get-Rows @"
SELECT CAST(SERVERPROPERTY('ProductVersion') AS varchar(30)) AS ProductVersion,
       CAST(SERVERPROPERTY('ProductLevel') AS varchar(30)) AS ProductLevel,
       CAST(ISNULL(SERVERPROPERTY('ProductUpdateLevel'), 'none') AS varchar(30)) AS UpdateLevel,
       CAST(SERVERPROPERTY('Edition') AS varchar(60)) AS Edition,
       (SELECT cpu_count FROM sys.dm_os_sys_info) AS SqlCpuCount,
       (SELECT physical_memory_kb / 1024 FROM sys.dm_os_sys_info) AS ServerMemoryMb,
       (SELECT CAST(value_in_use AS int) FROM sys.configurations WHERE name = 'max server memory (MB)') AS MaxServerMemoryMb,
       (SELECT host_platform FROM sys.dm_os_host_info) AS HostPlatform,
       (SELECT COUNT_BIG(*) FROM dbo.Claims) AS Claims,
       (SELECT COUNT_BIG(*) FROM dbo.ClaimDetails) AS ClaimDetails,
       (SELECT COUNT_BIG(*) FROM dbo.Payments) AS Payments,
       (SELECT COUNT_BIG(*) FROM dbo.Adjustments) AS Adjustments,
       (SELECT COUNT_BIG(*) FROM dbo.Patients) AS Patients
"@
$e = $env.Rows[0]
$cpuName = try { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim() } catch { 'unknown' }

Write-Host "SQL Server $($e.ProductVersion) $($e.ProductLevel) ($($e.UpdateLevel)) $($e.Edition) on $($e.HostPlatform)" -ForegroundColor Cyan
Write-Host "Claims: $($e.Claims)  Iterations: $Iterations  Cold cache: $([bool]$ColdCache)" -ForegroundColor Cyan

# ---- run --------------------------------------------------------------------
$results = @()
$caseNumber = 0
foreach ($case in $cases) {
    $caseNumber++
    foreach ($variant in 'Baseline', 'Optimized') {
        $sql = $case[$variant]
        Write-Host ("[{0}] {1} - {2}" -f $caseNumber, $case.Name, $variant)
        Invoke-NonQuery $resetSql
        if ($case.Prepare) { Invoke-NonQuery $case.Prepare[$variant] }
        [void] (Measure-Query $sql $false)   # warm-up (compiles the plan unless Prepare already did)
        $runs = @(1..$Iterations | ForEach-Object { Measure-Query $sql $false })
        $planRun = Measure-Query $sql $true
        $planIndex = 0
        foreach ($plan in $planRun.Plans) {
            $planIndex++
            $file = Join-Path $runDir ("plans\{0:00}-{1}-{2}.sqlplan" -f $caseNumber, $variant.ToLower(), $planIndex)
            [IO.File]::WriteAllText($file, $plan)
        }
        $results += [pscustomobject]@{
            Case         = $caseNumber
            Name         = $case.Name
            Variant      = $variant
            LogicalReads = (Get-Median ($runs | ForEach-Object { $_.LogicalReads }))
            SessionReads = (Get-Median ($runs | ForEach-Object { $_.SessionReads }))
            CpuMs        = (Get-Median ($runs | ForEach-Object { $_.CpuMs }))
            ElapsedMs    = [math]::Round((Get-Median ($runs | ForEach-Object { $_.ElapsedMs })), 1)
            Plans        = $planRun.Plans.Count
            Sql          = $sql
        }
    }
}
$connection.Close()

# ---- report -----------------------------------------------------------------
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine("# Query performance results ($runId)")
[void]$md.AppendLine()
[void]$md.AppendLine("Measured by ``database/performance-tests/Measure-QueryPerformance.ps1``. Median of $Iterations warm runs after one warm-up run" + $(if ($ColdCache) { ' (buffer pool cleared before every run)' } else { '' }) + '.')
[void]$md.AppendLine()
[void]$md.AppendLine('| Environment | |')
[void]$md.AppendLine('|---|---|')
[void]$md.AppendLine("| SQL Server | $($e.ProductVersion) $($e.ProductLevel) ($($e.UpdateLevel)), $($e.Edition), $($e.HostPlatform) |")
[void]$md.AppendLine("| CPU | $cpuName, $($e.SqlCpuCount) logical processors visible to SQL Server |")
[void]$md.AppendLine("| Memory | $($e.ServerMemoryMb) MB physical, max server memory $($e.MaxServerMemoryMb) MB |")
[void]$md.AppendLine("| Data | $($e.Claims) claims, $($e.ClaimDetails) claim lines, $($e.Payments) payments, $($e.Adjustments) adjustments, $($e.Patients) patients |")
[void]$md.AppendLine()
[void]$md.AppendLine('| # | Test | Variant | Logical reads (STATISTICS IO) | Session logical reads | CPU ms | Elapsed ms |')
[void]$md.AppendLine('|---|---|---|---:|---:|---:|---:|')
foreach ($r in $results) {
    [void]$md.AppendLine(("| {0} | {1} | {2} | {3:n0} | {4:n0} | {5:n0} | {6:n1} |" -f $r.Case, $r.Name, $r.Variant, $r.LogicalReads, $r.SessionReads, $r.CpuMs, $r.ElapsedMs))
}
[void]$md.AppendLine()
[void]$md.AppendLine('Notes:')
[void]$md.AppendLine('* SET STATISTICS IO does not count reads made inside scalar user-defined functions; the session logical reads column (from sys.dm_exec_sessions) does. It also includes a few reads for the SET and DMV statements the harness itself runs.')
[void]$md.AppendLine('* CPU time comes from sys.dm_exec_sessions, which reports whole milliseconds, so very fast queries can show 0. For parallel plans CPU can exceed elapsed time.')
[void]$md.AppendLine('* Elapsed time is measured on the client and includes reading every row.')

[IO.File]::WriteAllText((Join-Path $runDir 'results.md'), $md.ToString())
[pscustomobject]@{
    RunId = $runId; Iterations = $Iterations; ColdCache = [bool]$ColdCache; Cpu = $cpuName
    Environment = ($e | Select-Object ProductVersion, ProductLevel, UpdateLevel, Edition, HostPlatform, SqlCpuCount, ServerMemoryMb, MaxServerMemoryMb, Claims, ClaimDetails, Payments, Adjustments, Patients)
    Results = $results
} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $runDir 'results.json') -Encoding utf8

$results | Format-Table Case, Variant, LogicalReads, SessionReads, CpuMs, ElapsedMs -AutoSize | Out-String -Width 200 | Write-Host
Write-Host "Results written to $runDir" -ForegroundColor Green
