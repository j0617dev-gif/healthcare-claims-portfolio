<#
.SYNOPSIS
    End-to-end test of the SSIS import packages against a throwaway database.

.DESCRIPTION
    1. Deploys a fresh database (default HealthcareClaims_EtlTest) with database\deploy.ps1.
       The synthetic data generator is deterministic, so the sample files always meet
       the same claims and balances.
    2. Runs etl\packages\*.dtsx through etl\Invoke-SsisImport.ps1 with the sample files.
    3. Checks run status, row counts, error codes per layer, loaded rows and claim
       balances, safe reruns (Skipped, ForceReload) and the failure path (OnError).
    4. Drops the test database unless -KeepDatabase is given.

    Requirements: Windows, SQL Server 2022 Integration Services (DTExec), sqlcmd, and a
    Windows login that can create databases. The development database is not touched.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tests\etl\Test-EtlImports.ps1
#>
[CmdletBinding()]
param(
    [string]$ServerInstance = 'localhost',
    [string]$Database = 'HealthcareClaims_EtlTest',
    [switch]$KeepDatabase
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$runImport = Join-Path $repo 'etl\Invoke-SsisImport.ps1'
$claimsFile = Join-Path $repo 'etl\sample-data\claims_2026-12-01.csv'
$paymentsFile = Join-Path $repo 'etl\sample-data\payments_2026-12-08.csv'

$script:results = New-Object System.Collections.Generic.List[object]

function Invoke-Query([string]$Sql) {
    $connection = New-Object System.Data.SqlClient.SqlConnection("Server=$ServerInstance;Database=$Database;Integrated Security=SSPI;Application Name=Test-EtlImports")
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        $command.CommandText = $Sql
        $table = New-Object System.Data.DataTable
        $table.Load($command.ExecuteReader())
        return , $table
    }
    finally { $connection.Dispose() }
}

function Test-Equal([string]$Name, $Expected, $Actual) {
    $passed = "$Expected" -eq "$Actual"
    $script:results.Add([pscustomobject]@{ Result = $(if ($passed) { 'PASS' } else { 'FAIL' }); Test = $Name; Expected = "$Expected"; Actual = "$Actual" })
}

# Runs one package. Returns $true when DTExec succeeded; output is shown only on an unexpected result.
function Invoke-Import([string]$Package, [string]$File, [switch]$ForceReload, [switch]$ExpectFailure) {
    $succeeded = $true
    $output = try { & $runImport -Package $Package -SourceFile $File -ServerInstance $ServerInstance -Database $Database -ForceReload:$ForceReload *>&1 }
              catch { $succeeded = $false; $_ }
    if ($succeeded -eq [bool]$ExpectFailure) { $output | Out-String | Write-Host }
    return $succeeded
}

function Get-LastRun([string]$Package) {
    $row = (Invoke-Query "SELECT TOP (1) * FROM dbo.ImportLogs WHERE PackageName = '$Package' ORDER BY ImportLogId DESC;").Rows[0]
    return $row
}

function Get-RunSummary($Run) {
    return '{0} read={1} loaded={2} rejected={3} skipped={4}' -f $Run.Status, $Run.RowsRead, $Run.RowsLoaded, $Run.RowsRejected, $Run.RowsSkipped
}

# "Source:CODE=count" pairs in a stable order, e.g. "Database:DATE_ORDER=1, Pipeline:UNKNOWN_PAYER=1"
function Get-ErrorProfile([int]$ImportLogId) {
    $table = Invoke-Query "SELECT ErrorSource, ErrorCode, COUNT(*) AS N FROM dbo.ImportErrors WHERE ImportLogId = $ImportLogId GROUP BY ErrorSource, ErrorCode ORDER BY ErrorSource, ErrorCode;"
    return ($table.Rows | ForEach-Object { '{0}:{1}={2}' -f $_.ErrorSource, $_.ErrorCode, $_.N }) -join ', '
}

function Get-ClaimState([string]$ClaimNumber) {
    $row = (Invoke-Query "SELECT StatusCode, BalanceAmount FROM dbo.Claims WHERE ClaimNumber = '$ClaimNumber';").Rows[0]
    if ($null -eq $row) { return 'missing' }
    return '{0} {1:0.00}' -f $row.StatusCode, $row.BalanceAmount
}

# ---- 1. Fresh database -------------------------------------------------------------------
Write-Host "Deploying test database $Database on $ServerInstance ..."
& (Join-Path $repo 'database\deploy.ps1') -ServerInstance $ServerInstance -Database $Database -Recreate | Out-Null

try {
    # Precondition: the claims the payments file refers to are open with the expected balances.
    Test-Equal 'Precondition: CLM000099994' 'Submitted 926.00' (Get-ClaimState 'CLM000099994')
    Test-Equal 'Precondition: CLM000099953' 'Submitted 260.00' (Get-ClaimState 'CLM000099953')
    Test-Equal 'Precondition: CLM000099904' 'Submitted 437.00' (Get-ClaimState 'CLM000099904')
    Test-Equal 'Precondition: CLM000099872' 'Submitted 447.00' (Get-ClaimState 'CLM000099872')

    # ---- 2. Claims ---------------------------------------------------------------------------
    Test-Equal 'Claims import: DTExec succeeds' $true (Invoke-Import 'ImportClaims' $claimsFile)
    $run = Get-LastRun 'ImportClaims'
    Test-Equal 'Claims import: status and counts' 'SucceededWithErrors read=31 loaded=10 rejected=20 skipped=1' (Get-RunSummary $run)
    Test-Equal 'Claims import: errors by layer and code' ('Database:CLAIM_HAS_INVALID_LINES=4, Database:DATE_ORDER=1, Database:DUPLICATE_IN_FILE=1, ' +
        'Database:FUTURE_DATE=2, Database:INCONSISTENT_HEADER=2, Database:INVALID_AMOUNT=1, Database:INVALID_CODE=2, Database:INVALID_DATE=2, ' +
        'Database:INVALID_NUMBER=1, Pipeline:MISSING_REQUIRED=2, Pipeline:UNKNOWN_PATIENT=1, Pipeline:UNKNOWN_PAYER=1, Pipeline:UNKNOWN_PROVIDER=1, ' +
        'Pipeline:UNREADABLE_ROW=1') (Get-ErrorProfile $run.ImportLogId)
    $loaded = (Invoke-Query "SELECT COUNT(*) AS Claims, SUM(TotalCharge) AS Charges, (SELECT COUNT(*) FROM dbo.ClaimDetails d JOIN dbo.Claims c ON c.ClaimId = d.ClaimId WHERE c.ImportLogId = $($run.ImportLogId)) AS Lines, (SELECT COUNT(*) FROM dbo.ClaimStatusHistory h JOIN dbo.Claims c ON c.ClaimId = h.ClaimId WHERE c.ImportLogId = $($run.ImportLogId)) AS History FROM dbo.Claims WHERE ImportLogId = $($run.ImportLogId) AND StatusCode = 'Submitted';").Rows[0]
    Test-Equal 'Claims import: loaded claims, lines, charges, history' 'claims=6 lines=10 charges=1720.00 history=6' ('claims={0} lines={1} charges={2:0.00} history={3}' -f $loaded.Claims, $loaded.Lines, $loaded.Charges, $loaded.History)

    $unreadable = (Invoke-Query "SELECT RecordKey FROM dbo.ImportErrors WHERE ImportLogId = $($run.ImportLogId) AND ErrorCode = 'UNREADABLE_ROW';").Rows[0].RecordKey
    $sibling = (Invoke-Query "SELECT ErrorCode FROM dbo.ImportErrors WHERE ImportLogId = $($run.ImportLogId) AND RecordKey = 'CLM600000021' AND ErrorSource = 'Database';").Rows[0].ErrorCode
    Test-Equal 'Unreadable line is linked to its claim; the claim''s other line is rejected' 'CLM600000021 CLAIM_HAS_INVALID_LINES' ("$unreadable $sibling")

    Test-Equal 'Claims rerun: DTExec succeeds' $true (Invoke-Import 'ImportClaims' $claimsFile)
    Test-Equal 'Claims rerun: file is skipped' 'Skipped read=0 loaded=0 rejected=0 skipped=0' (Get-RunSummary (Get-LastRun 'ImportClaims'))

    # Failure path: the file is locked (as if the sender were still writing it).
    $lockedFile = Join-Path ([IO.Path]::GetTempPath()) ('claims_locked_{0}.csv' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    Copy-Item -LiteralPath $claimsFile -Destination $lockedFile
    $lock = [IO.File]::Open($lockedFile, 'Open', 'Read', 'None')
    try { Test-Equal 'Locked file: DTExec fails' $false (Invoke-Import 'ImportClaims' $lockedFile -ExpectFailure) }
    finally { $lock.Dispose(); Remove-Item -LiteralPath $lockedFile }
    $failed = Get-LastRun 'ImportClaims'
    Test-Equal 'Locked file: OnError marks the run Failed with a message' 'Failed True' ('{0} {1}' -f $failed.Status, (-not [string]::IsNullOrWhiteSpace("$($failed.ErrorMessage)")))

    # ---- 3. Payments -------------------------------------------------------------------------
    Test-Equal 'Payments import: DTExec succeeds' $true (Invoke-Import 'ImportPayments' $paymentsFile)
    $run = Get-LastRun 'ImportPayments'
    Test-Equal 'Payments import: status and counts' 'SucceededWithErrors read=19 loaded=4 rejected=14 skipped=1' (Get-RunSummary $run)
    Test-Equal 'Payments import: errors by layer and code' ('Database:CLAIM_CLOSED=1, Database:DUPLICATE_IN_FILE=1, Database:FUTURE_DATE=1, ' +
        'Database:INCOMPLETE_ADJUSTMENT=1, Database:INVALID_AMOUNT=1, Database:INVALID_CODE=2, Database:INVALID_DATE=1, Database:OVERPAYMENT=1, ' +
        'Database:PAYER_MISMATCH=1, Database:PAYMENT_BEFORE_SERVICE=1, Pipeline:MISSING_REQUIRED=1, Pipeline:UNKNOWN_CLAIM=1, Pipeline:UNKNOWN_PAYER=1') (Get-ErrorProfile $run.ImportLogId)
    $posted = (Invoke-Query "SELECT (SELECT COUNT(*) FROM dbo.Payments WHERE ImportLogId = $($run.ImportLogId)) AS Payments, (SELECT COUNT(*) FROM dbo.Adjustments WHERE ImportLogId = $($run.ImportLogId)) AS Adjustments;").Rows[0]
    Test-Equal 'Payments import: payments and adjustments posted' 'payments=4 adjustments=2' ('payments={0} adjustments={1}' -f $posted.Payments, $posted.Adjustments)
    Test-Equal 'Payment + CO-45 closes CLM000099994' 'Paid 0.00' (Get-ClaimState 'CLM000099994')
    Test-Equal 'Check + CO-45 closes CLM000099904' 'Paid 0.00' (Get-ClaimState 'CLM000099904')
    Test-Equal 'Partial payment on CLM000099953' 'PartiallyPaid 160.00' (Get-ClaimState 'CLM000099953')
    Test-Equal 'Running total: first row posts, overpaying row rejected (CLM000099872)' 'PartiallyPaid 247.00' (Get-ClaimState 'CLM000099872')

    Test-Equal 'Payments rerun: DTExec succeeds' $true (Invoke-Import 'ImportPayments' $paymentsFile)
    Test-Equal 'Payments rerun: file is skipped' 'Skipped read=0 loaded=0 rejected=0 skipped=0' (Get-RunSummary (Get-LastRun 'ImportPayments'))

    Test-Equal 'Payments ForceReload: DTExec succeeds' $true (Invoke-Import 'ImportPayments' $paymentsFile -ForceReload)
    Test-Equal 'Payments ForceReload: posted rows are skipped, nothing loads twice' 'SucceededWithErrors read=19 loaded=0 rejected=13 skipped=6' (Get-RunSummary (Get-LastRun 'ImportPayments'))
    $total = (Invoke-Query "SELECT COUNT(*) AS N FROM dbo.Payments WHERE PaymentReference LIKE 'ERA20261208%' OR PaymentReference LIKE 'CHK20261208%';").Rows[0].N
    Test-Equal 'Payments ForceReload: still 4 payments from the file' 4 $total
}
finally {
    if (-not $KeepDatabase) {
        Write-Host "Dropping test database $Database ..."
        $connection = New-Object System.Data.SqlClient.SqlConnection("Server=$ServerInstance;Database=master;Integrated Security=SSPI")
        try {
            [System.Data.SqlClient.SqlConnection]::ClearAllPools()
            $connection.Open()
            $command = $connection.CreateCommand()
            $command.CommandText = "IF DB_ID(N'$Database') IS NOT NULL BEGIN ALTER DATABASE [$Database] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$Database]; END;"
            [void]$command.ExecuteNonQuery()
        }
        finally { $connection.Dispose() }
    }
}

$script:results | Format-Table -AutoSize -Wrap | Out-String -Width 220 | Write-Host
$failures = @($script:results | Where-Object { $_.Result -eq 'FAIL' }).Count
if ($failures -gt 0) { throw "$failures of $($script:results.Count) ETL tests failed." }
Write-Host "All $($script:results.Count) ETL tests passed."
