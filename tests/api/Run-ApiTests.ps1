<#
.SYNOPSIS
    Runs the API tests, including the ones that call the stored procedures, against a throwaway database.

.DESCRIPTION
    1. Deploys a small database (default HealthcareClaims_ApiTest, 5,000 synthetic claims)
       with database\deploy.ps1.
    2. With -LeastPrivilegeLogin, creates a temporary SQL login whose only permission
       is membership in the claims_api role (EXECUTE on the API's procedures), so the
       tests prove the API needs nothing more. Needs SQL Server authentication enabled.
    3. Sets HEALTHCARECLAIMS_TEST_CONNECTION for this process only and runs dotnet test.
    4. Drops the test database (and the temporary login) unless -KeepDatabase is given.

    The development database is not touched: the tests refuse to run against a
    database whose name does not contain "Test".

    Authentication for deployment: Windows authentication by default. With -SqlUser
    (for example against a SQL Server container) the password is read from the
    SQLCMDPASSWORD environment variable, as deploy.ps1 does. No password is written
    to disk or passed on a command line.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tests\api\Run-ApiTests.ps1
    $env:SQLCMDPASSWORD = '...'; .\tests\api\Run-ApiTests.ps1 -ServerInstance 'localhost,14333' -SqlUser sa -LeastPrivilegeLogin
#>
[CmdletBinding()]
param(
    [string] $ServerInstance = 'localhost',
    [string] $Database = 'HealthcareClaims_ApiTest',
    [string] $SqlUser,
    [switch] $LeastPrivilegeLogin,
    [switch] $KeepDatabase,
    [string] $ResultsDirectory
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

if ($Database -notmatch '^[A-Za-z][A-Za-z0-9_]*Test[A-Za-z0-9_]*$') {
    throw "The test database name must contain 'Test' and only letters, digits and underscores (got '$Database')."
}

# ---- tools ---------------------------------------------------------------------
$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue).Source
if (-not $dotnet -and $env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Microsoft\dotnet\dotnet.exe'))) {
    $dotnet = Join-Path $env:LOCALAPPDATA 'Microsoft\dotnet\dotnet.exe'
}
if (-not $dotnet) { throw 'The .NET SDK (dotnet) was not found.' }

$sqlcmd = (Get-Command sqlcmd -ErrorAction SilentlyContinue).Source
if (-not $sqlcmd -and $env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Programs\go-sqlcmd\sqlcmd.exe'))) {
    $sqlcmd = Join-Path $env:LOCALAPPDATA 'Programs\go-sqlcmd\sqlcmd.exe'
}
if (-not $sqlcmd) { throw 'sqlcmd was not found.' }

$adminArgs = @('-S', $ServerInstance, '-b', '-C', '-h', '-1', '-W')
if ($SqlUser) {
    if (-not $env:SQLCMDPASSWORD) { throw 'Set the SQLCMDPASSWORD environment variable when using -SqlUser.' }
    $adminArgs += @('-U', $SqlUser)
}
else { $adminArgs += '-E' }

# Runs T-SQL as the deploying (administrator) account. $(Name) in the text is a
# sqlcmd variable; sqlcmd resolves it from the environment, so secrets stay off the command line.
function Invoke-AdminQuery([string] $Query, [string] $TargetDatabase = 'master') {
    $output = & $sqlcmd @adminArgs -d $TargetDatabase -Q "SET NOCOUNT ON; $Query" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed: $output" }
    return ($output | Where-Object { "$_".Trim() }) -join "`n"
}

# ---- 1. deploy -----------------------------------------------------------------
$deployArgs = @{
    ServerInstance = $ServerInstance
    Database       = $Database
    Recreate       = $true
    ClaimCount     = 5000
    PatientCount   = 2000
    ProviderCount  = 50
}
if ($SqlUser) { $deployArgs.SqlUser = $SqlUser }

Write-Host "Deploying $Database on $ServerInstance..." -ForegroundColor Cyan
& (Join-Path $repo 'database/deploy.ps1') @deployArgs | Out-Null

$builder = New-Object System.Data.Common.DbConnectionStringBuilder
$builder['Server'] = $ServerInstance
$builder['Database'] = $Database
$builder['Encrypt'] = 'true'
$builder['TrustServerCertificate'] = 'true'      # local or container SQL Server with a self-signed certificate
$builder['Application Name'] = 'HealthcareClaims.Api.Tests'

$appLogin = $null
$previousConnection = $env:HEALTHCARECLAIMS_TEST_CONNECTION
$exitCode = 1
try {
    # ---- 2. connection for the tests -------------------------------------------
    if ($LeastPrivilegeLogin) {
        if ((Invoke-AdminQuery "SELECT CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int);") -eq '1') {
            throw '-LeastPrivilegeLogin needs SQL Server authentication, but this instance accepts Windows authentication only.'
        }
        $appLogin = 'claims_api_test_' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
        $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
        $bytes = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $env:CLAIMS_API_TEST_PASSWORD = (-join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })) + 'Aa7!'

        Invoke-AdminQuery "CREATE LOGIN [$appLogin] WITH PASSWORD = N'`$(CLAIMS_API_TEST_PASSWORD)', CHECK_POLICY = OFF;" | Out-Null
        Invoke-AdminQuery "CREATE USER [$appLogin] FOR LOGIN [$appLogin]; ALTER ROLE claims_api ADD MEMBER [$appLogin];" $Database | Out-Null
        Write-Host "Tests connect as $appLogin (member of claims_api only)." -ForegroundColor Cyan

        $builder['User ID'] = $appLogin
        $builder['Password'] = $env:CLAIMS_API_TEST_PASSWORD
    }
    elseif ($SqlUser) {
        $builder['User ID'] = $SqlUser
        $builder['Password'] = $env:SQLCMDPASSWORD
    }
    else {
        $builder['Integrated Security'] = 'true'
    }

    # ---- 3. test ----------------------------------------------------------------
    $env:HEALTHCARECLAIMS_TEST_CONNECTION = $builder.ConnectionString
    $testArgs = @('test', (Join-Path $repo 'tests/api/HealthcareClaims.Api.Tests'), '--logger', 'console;verbosity=normal')
    if ($ResultsDirectory) { $testArgs += @('--logger', 'trx', '--results-directory', $ResultsDirectory) }
    & $dotnet @testArgs
    $exitCode = $LASTEXITCODE
}
finally {
    # ---- 4. clean up -------------------------------------------------------------
    $env:HEALTHCARECLAIMS_TEST_CONNECTION = $previousConnection
    Remove-Item Env:CLAIMS_API_TEST_PASSWORD -ErrorAction SilentlyContinue

    try {
        if ($KeepDatabase) {
            if ($appLogin) { Invoke-AdminQuery "DROP USER IF EXISTS [$appLogin];" $Database | Out-Null }
            Write-Host "Kept database $Database." -ForegroundColor Yellow
        }
        else {
            Write-Host "Dropping $Database..." -ForegroundColor Cyan
            Invoke-AdminQuery "IF DB_ID(N'$Database') IS NOT NULL BEGIN ALTER DATABASE [$Database] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$Database]; END;" | Out-Null
        }
        if ($appLogin) { Invoke-AdminQuery "DROP LOGIN [$appLogin];" | Out-Null }
    }
    catch { Write-Warning "Clean-up failed: $_" }
}

if ($exitCode -ne 0) { Write-Host 'API tests FAILED.' -ForegroundColor Red }
else { Write-Host 'API tests passed.' -ForegroundColor Green }
exit $exitCode
