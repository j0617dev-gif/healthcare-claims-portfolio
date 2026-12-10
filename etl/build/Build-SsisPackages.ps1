<#
.SYNOPSIS
    Generates etl/packages/ImportClaims.dtsx and ImportPayments.dtsx.

.DESCRIPTION
    The packages are built with Microsoft's SSIS object model (the same API the
    SSIS designer uses) from the definitions in this script and the code in
    SsisPackageBuilder.cs. Each package is validated against the database and the
    matching sample file before it is saved; the script stops if validation
    reports an error.

    Requirements
      * Windows PowerShell 5.1 (the SSIS assemblies need .NET Framework; PowerShell 7 cannot load them)
      * SQL Server 2022 Integration Services (assemblies version 16.0.0.0 in the GAC)
      * Microsoft OLE DB Driver for SQL Server (MSOLEDBSQL)
      * The HealthcareClaims database deployed with database/deploy.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File etl\build\Build-SsisPackages.ps1
#>
[CmdletBinding()]
param(
    [string]$ServerInstance = 'localhost',
    [string]$Database = 'HealthcareClaims',
    [string]$OutputFolder   # default: etl\packages
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Run this script with Windows PowerShell 5.1 (powershell.exe): the SSIS assemblies require .NET Framework.'
}

$etlRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $OutputFolder) { $OutputFolder = Join-Path $etlRoot 'packages' }
$OutputFolder = [IO.Path]::GetFullPath($OutputFolder)
New-Item -ItemType Directory -Force -Path $OutputFolder | Out-Null

# --- Compile the builder against the SSIS 2022 assemblies --------------------------------------
$gac = Join-Path $env:WINDIR 'Microsoft.NET\assembly'
$token = 'v4.0_16.0.0.0__89845dcd8080cc91'
$references = @(
    "$gac\GAC_MSIL\Microsoft.SqlServer.ManagedDTS\$token\Microsoft.SqlServer.ManagedDTS.dll",
    "$gac\GAC_MSIL\Microsoft.SqlServer.DTSPipelineWrap\$token\Microsoft.SqlServer.DTSPipelineWrap.dll",
    "$gac\GAC_64\Microsoft.SqlServer.DTSRuntimeWrap\$token\Microsoft.SqlServer.DTSRuntimeWrap.dll",
    "$gac\GAC_64\Microsoft.SqlServer.SQLTask\$token\Microsoft.SqlServer.SQLTask.dll"
)
foreach ($reference in $references) {
    if (-not (Test-Path -LiteralPath $reference)) {
        throw "SSIS 2022 assembly not found: $reference. Install SQL Server 2022 Integration Services."
    }
}
Add-Type -Path (Join-Path $PSScriptRoot 'SsisPackageBuilder.cs') -ReferencedAssemblies ($references + 'System.Core')

# --- Package definitions ----------------------------------------------------------------------
function New-Lookup([string]$Name, [string]$KeyColumn, [string]$ReferenceQuery, [string]$ErrorCode, [string]$ErrorMessage) {
    $lookup = New-Object HealthcareClaims.Etl.LookupSpec
    $lookup.Name = $Name
    $lookup.KeyColumn = $KeyColumn
    $lookup.ReferenceQuery = $ReferenceQuery
    $lookup.ErrorCode = $ErrorCode
    $lookup.ErrorMessage = $ErrorMessage
    return $lookup
}

# Error codes and messages match the T-SQL validation procedures, so the import
# history shows one vocabulary whichever layer rejected a row.
$claims = New-Object HealthcareClaims.Etl.ImportPackageSpec
$claims.PackageName = 'ImportClaims'
$claims.Description = 'Imports claim lines from a CSV file: stage, validate, load. Portfolio demonstration with synthetic data.'
$claims.FileConnectionName = 'ClaimsFile'
$claims.DefaultSourceFilePath = 'C:\HealthcareClaims\Inbound\claims.csv'
$claims.BuildSourceFilePath = Join-Path $etlRoot 'sample-data\claims_2026-12-01.csv'
$claims.Columns = 'ClaimNumber', 'PatientMRN', 'ProviderNPI', 'PayerCode', 'ServiceFromDate', 'ServiceToDate',
                  'SubmittedDate', 'LineNumber', 'ProcedureCode', 'Modifier', 'DiagnosisCode', 'Units', 'ChargeAmount'
$claims.RequiredColumns = 'ClaimNumber', 'PatientMRN', 'ProviderNPI', 'PayerCode', 'ServiceFromDate', 'SubmittedDate',
                          'LineNumber', 'ProcedureCode', 'DiagnosisCode', 'Units', 'ChargeAmount'
$claims.UpperCaseColumns = 'ClaimNumber', 'PatientMRN', 'PayerCode'
$claims.RecordKeyColumn = 'ClaimNumber'
$claims.Lookups = @(
    (New-Lookup 'Payer exists' 'PayerCode' 'SELECT CAST(PayerCode AS nvarchar(50)) AS PayerCode FROM dbo.InsurancePayers WHERE IsActive = 1;' 'UNKNOWN_PAYER' 'No active payer has this payer code.'),
    (New-Lookup 'Provider exists' 'ProviderNPI' 'SELECT CAST(NPI AS nvarchar(50)) AS ProviderNPI FROM dbo.Providers WHERE IsActive = 1;' 'UNKNOWN_PROVIDER' 'No active provider has this NPI.'),
    (New-Lookup 'Patient exists' 'PatientMRN' 'SELECT CAST(MRN AS nvarchar(50)) AS PatientMRN FROM dbo.Patients;' 'UNKNOWN_PATIENT' 'No patient has this MRN.')
)
$claims.StagingTable = '[stg].[ClaimLines]'
$claims.ValidateProcedure = 'dbo.usp_Import_ValidateClaims'
$claims.LoadProcedure = 'dbo.usp_Import_LoadClaims'

$payments = New-Object HealthcareClaims.Etl.ImportPackageSpec
$payments.PackageName = 'ImportPayments'
$payments.Description = 'Imports payer remittance lines from a CSV file: stage, validate, post. Portfolio demonstration with synthetic data.'
$payments.FileConnectionName = 'PaymentsFile'
$payments.DefaultSourceFilePath = 'C:\HealthcareClaims\Inbound\payments.csv'
$payments.BuildSourceFilePath = Join-Path $etlRoot 'sample-data\payments_2026-12-08.csv'
$payments.Columns = 'PaymentReference', 'ClaimNumber', 'PayerCode', 'PaymentDate', 'PaidAmount',
                    'AdjustmentReasonCode', 'AdjustmentAmount', 'PaymentMethod'
$payments.RequiredColumns = 'PaymentReference', 'ClaimNumber', 'PayerCode', 'PaymentDate', 'PaidAmount', 'PaymentMethod'
$payments.UpperCaseColumns = 'ClaimNumber', 'PayerCode', 'AdjustmentReasonCode'
$payments.RecordKeyColumn = 'PaymentReference'
$payments.Lookups = @(
    (New-Lookup 'Payer exists' 'PayerCode' 'SELECT CAST(PayerCode AS nvarchar(50)) AS PayerCode FROM dbo.InsurancePayers WHERE IsActive = 1;' 'UNKNOWN_PAYER' 'No active payer has this payer code.'),
    (New-Lookup 'Claim exists' 'ClaimNumber' 'SELECT CAST(ClaimNumber AS nvarchar(50)) AS ClaimNumber FROM dbo.Claims;' 'UNKNOWN_CLAIM' 'No claim has this claim number.')
)
$payments.StagingTable = '[stg].[PaymentLines]'
$payments.ValidateProcedure = 'dbo.usp_Import_ValidatePayments'
$payments.LoadProcedure = 'dbo.usp_Import_LoadPayments'

# --- Build, validate, save --------------------------------------------------------------------
$failed = $false
foreach ($spec in @($claims, $payments)) {
    $path = Join-Path $OutputFolder ($spec.PackageName + '.dtsx')
    Write-Host "Building $($spec.PackageName) ..."
    $result = [HealthcareClaims.Etl.SsisPackageBuilder]::Build($spec, $ServerInstance, $Database, $path)
    foreach ($warning in $result.Warnings) { Write-Warning $warning }
    if ($result.Errors.Count -gt 0) {
        foreach ($message in $result.Errors) { Write-Host "  ERROR $message" -ForegroundColor Red }
        $failed = $true
    }
    else {
        Write-Host "  Validated and saved: $path"
    }
}
if ($failed) { throw 'Package validation failed; no package with errors was saved.' }
