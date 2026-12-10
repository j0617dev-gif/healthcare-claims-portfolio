<#
.SYNOPSIS
    Runs one import package with DTExec and prints the resulting dbo.ImportLogs row.

.DESCRIPTION
    Sets the package variables on the DTExec command line (/Set), so the same
    package runs against any file and any SQL Server instance. The packages use
    Windows authentication.

    DTExec exit codes: 0 = success, 1 = failure, 3 = canceled, 4 = package not found,
    5 = package could not be loaded, 6 = command line error.

.EXAMPLE
    .\etl\Invoke-SsisImport.ps1 -Package ImportClaims -SourceFile .\etl\sample-data\claims_2026-12-01.csv

.EXAMPLE
    .\etl\Invoke-SsisImport.ps1 -Package ImportPayments -SourceFile .\etl\sample-data\payments_2026-12-08.csv -ForceReload
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('ImportClaims', 'ImportPayments')]
    [string]$Package,

    [Parameter(Mandatory = $true)]
    [string]$SourceFile,

    [string]$ServerInstance = 'localhost',
    [string]$Database = 'HealthcareClaims',
    [switch]$ForceReload,
    [string]$DTExecPath = 'C:\Program Files\Microsoft SQL Server\160\DTS\Binn\DTExec.exe'
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $DTExecPath)) {
    throw "DTExec not found at '$DTExecPath'. Install SQL Server 2022 Integration Services or pass -DTExecPath."
}
$packagePath = Join-Path $PSScriptRoot "packages\$Package.dtsx"
if (-not (Test-Path -LiteralPath $packagePath)) {
    throw "Package not found: $packagePath. Run etl\build\Build-SsisPackages.ps1 first."
}
$sourcePath = (Resolve-Path -LiteralPath $SourceFile).Path

$arguments = @(
    '/F', $packagePath,
    '/Set', "\Package.Variables[User::SourceFilePath].Properties[Value];$sourcePath",
    '/Set', "\Package.Variables[User::ServerName].Properties[Value];$ServerInstance",
    '/Set', "\Package.Variables[User::DatabaseName].Properties[Value];$Database",
    '/Set', "\Package.Variables[User::ForceReload].Properties[Value];$([bool]$ForceReload)",
    '/Reporting', 'EW'
)

Write-Host "Running $Package for $(Split-Path -Leaf $sourcePath) ..."
& $DTExecPath @arguments
$exitCode = $LASTEXITCODE

# Show the run this execution logged (newest row for the package).
$connection = New-Object System.Data.SqlClient.SqlConnection("Server=$ServerInstance;Database=$Database;Integrated Security=SSPI;Application Name=Invoke-SsisImport")
try {
    $connection.Open()
    $command = $connection.CreateCommand()
    $command.CommandText = @'
SELECT TOP (1) ImportLogId, Status, RowsRead, RowsLoaded, RowsRejected, RowsSkipped, ErrorMessage
FROM dbo.ImportLogs
WHERE PackageName = @PackageName
ORDER BY ImportLogId DESC;
'@
    [void]$command.Parameters.AddWithValue('@PackageName', $Package)
    $table = New-Object System.Data.DataTable
    $table.Load($command.ExecuteReader())
    $table | Format-List | Out-String | Write-Host
}
finally {
    $connection.Dispose()
}

if ($exitCode -ne 0) { throw "DTExec failed with exit code $exitCode." }
