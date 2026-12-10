<#
.SYNOPSIS
    Runs the browser tests (Playwright + axe-core) against a throwaway database.

.DESCRIPTION
    1. Deploys a small database (default HealthcareClaims_E2eTest, 5,000 synthetic
       claims) with database\deploy.ps1, and adds one synthetic import run
       (fixtures\import-run.sql) so the import pages have data.
    2. Sets E2E_CONNECTION for this process only and runs "npx playwright test".
       Playwright starts its own API (port 5199) and Angular dev server (port 4299)
       against that database; see playwright.config.ts.
    3. Drops the database unless -KeepDatabase is given.

    The tests create claims, post payments and change statuses, so they refuse to
    run against a database whose name does not contain "Test".

    Authentication: Windows authentication by default. With -SqlUser (for example
    against a SQL Server container) the password is read from the SQLCMDPASSWORD
    environment variable, as deploy.ps1 does.

    Before the first run: npm ci, then npx playwright install chromium, in tests\e2e,
    and npm ci in frontend.

    Run one copy at a time on a machine. With a second browser-test run going at the
    same time (each starts an API, a dev server and Chromium), SQL Server was left
    short of memory and pages that normally load in about 2 seconds missed the
    tests' 10-second waits.

    Several -PlaywrightArgs need PowerShell to parse them as a list: call the script
    directly or through powershell -Command. With powershell -File they arrive as a
    single string.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tests\e2e\Run-E2eTests.ps1
    .\tests\e2e\Run-E2eTests.ps1 -PlaywrightArgs '--grep', 'keyboard'
#>
[CmdletBinding()]
param(
    [string] $ServerInstance = 'localhost',
    [string] $Database = 'HealthcareClaims_E2eTest',
    [string] $SqlUser,
    [switch] $KeepDatabase,
    [string[]] $PlaywrightArgs = @()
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

if (-not (Test-Path (Join-Path $PSScriptRoot 'node_modules/@playwright/test'))) {
    throw 'Run "npm ci" and "npx playwright install chromium" in tests\e2e first.'
}
if (-not (Test-Path (Join-Path $repo 'frontend/node_modules/@angular/cli'))) {
    throw 'Run "npm ci" in frontend first.'
}

$adminArgs = @('-S', $ServerInstance, '-b', '-C')
if ($SqlUser) {
    if (-not $env:SQLCMDPASSWORD) { throw 'Set the SQLCMDPASSWORD environment variable when using -SqlUser.' }
    $adminArgs += @('-U', $SqlUser)
}
else { $adminArgs += '-E' }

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

$exitCode = 1
$previous = @{ E2E_CONNECTION = $env:E2E_CONNECTION; DOTNET = $env:DOTNET }
try {
    Write-Host 'Adding the synthetic import run...' -ForegroundColor Cyan
    & $sqlcmd @adminArgs -d $Database -i (Join-Path $PSScriptRoot 'fixtures/import-run.sql')
    if ($LASTEXITCODE -ne 0) { throw 'The import-run fixture failed.' }

    # ---- 2. test ----------------------------------------------------------------
    $builder = New-Object System.Data.Common.DbConnectionStringBuilder
    $builder['Server'] = $ServerInstance
    $builder['Database'] = $Database
    $builder['Encrypt'] = 'true'
    $builder['TrustServerCertificate'] = 'true'      # local or container SQL Server with a self-signed certificate
    $builder['Application Name'] = 'HealthcareClaims.Api.E2e'
    if ($SqlUser) {
        $builder['User ID'] = $SqlUser
        $builder['Password'] = $env:SQLCMDPASSWORD
    }
    else { $builder['Integrated Security'] = 'true' }

    $env:E2E_CONNECTION = $builder.ConnectionString
    $env:DOTNET = $dotnet

    Push-Location $PSScriptRoot
    try {
        & npx playwright test @PlaywrightArgs
        $exitCode = $LASTEXITCODE
    }
    finally { Pop-Location }
}
finally {
    # ---- 3. clean up -------------------------------------------------------------
    $env:E2E_CONNECTION = $previous.E2E_CONNECTION
    $env:DOTNET = $previous.DOTNET

    try {
        if ($KeepDatabase) { Write-Host "Kept database $Database." -ForegroundColor Yellow }
        else {
            Write-Host "Dropping $Database..." -ForegroundColor Cyan
            & $sqlcmd @adminArgs -d master -Q "IF DB_ID(N'$Database') IS NOT NULL BEGIN ALTER DATABASE [$Database] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$Database]; END;" | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "sqlcmd exited with $LASTEXITCODE." }
        }
    }
    catch { Write-Warning "Clean-up failed: $_" }
}

if ($exitCode -ne 0) { Write-Host 'Browser tests FAILED.' -ForegroundColor Red }
else { Write-Host 'Browser tests passed.' -ForegroundColor Green }
exit $exitCode
