<#
.SYNOPSIS
    Deploys the shared data source and the three .rdl reports to a SQL Server
    Reporting Services 2022 server with the SSRS REST API (v2.0).

.DESCRIPTION
    NOT YET RUN AGAINST A REPORT SERVER. SSRS is not installed on the machine this
    project was built on, so this script has not been executed end to end. The
    reports themselves were checked by rendering them with the ReportViewer
    LocalReport engine (tests/reporting/ReportRenderCheck); see docs/REPORTING.md.
    If this script fails, the manual web-portal steps in docs/REPORTING.md do the
    same job.

    What it does:
      1. Creates the target folder if it does not exist.
      2. Creates or replaces the shared data source "HealthcareClaims"
         (Windows integrated security; no password is stored or sent).
      3. Uploads each .rdl in this folder, replacing an existing report.
      4. Points each report's "HealthcareClaims" data source at the shared one.

    Authentication to the report server uses the current Windows account
    (-UseDefaultCredentials) unless -Credential is given.

.EXAMPLE
    .\Deploy-Reports.ps1 -ReportPortalUrl http://localhost/reports

.EXAMPLE
    .\Deploy-Reports.ps1 -ReportPortalUrl https://reports.example.test/reports `
        -TargetFolder "/Healthcare Claims" -SqlServer "sql01" -Database HealthcareClaims
#>
[CmdletBinding()]
param(
    # The web portal URL, e.g. http://localhost/reports. The REST API is at <url>/api/v2.0.
    [Parameter(Mandatory)] [string] $ReportPortalUrl,
    [string] $TargetFolder = '/Healthcare Claims',
    [string] $SqlServer = 'localhost',
    [string] $Database = 'HealthcareClaims',
    [pscredential] $Credential
)

$ErrorActionPreference = 'Stop'
$api = $ReportPortalUrl.TrimEnd('/') + '/api/v2.0'
$reportsFolder = $PSScriptRoot
$dataSourceName = 'HealthcareClaims'      # must match <DataSourceReference> in the .rdl files

function Invoke-Ssrs {
    param([string] $Method, [string] $Path, $Body)
    $request = @{
        Method      = $Method
        Uri         = $api + $Path
        ContentType = 'application/json; charset=utf-8'
    }
    if ($Credential) { $request.Credential = $Credential } else { $request.UseDefaultCredentials = $true }
    if ($null -ne $Body) {
        # -InputObject keeps a single-item array an array (the DataSources PUT needs one).
        $json = ConvertTo-Json -InputObject $Body -Depth 10
        $request.Body = [Text.Encoding]::UTF8.GetBytes($json)
    }
    Invoke-RestMethod @request
}

# Returns the catalog item at a path, or $null when there is none.
function Get-CatalogItem {
    param([string] $ItemPath)
    $escaped = $ItemPath.Replace("'", "''")
    try {
        Invoke-Ssrs -Method Get -Path "/CatalogItems(Path='$([uri]::EscapeDataString($escaped))')"
    }
    catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { return $null }
        throw
    }
}

# Creates the item, or replaces it when an item already exists at that path.
function Set-CatalogItem {
    param([hashtable] $Item)
    $existing = Get-CatalogItem -ItemPath $Item.Path
    if ($existing) {
        Invoke-Ssrs -Method Put -Path "/CatalogItems($($existing.Id))" -Body $Item | Out-Null
        return Get-CatalogItem -ItemPath $Item.Path
    }
    return Invoke-Ssrs -Method Post -Path '/CatalogItems' -Body $Item
}

function Join-CatalogPath([string] $Folder, [string] $Name) {
    if ($Folder -eq '/') { return "/$Name" }
    return "$($Folder.TrimEnd('/'))/$Name"
}

# 1. Folder (one level below the root is enough for this project).
if (-not (Get-CatalogItem -ItemPath $TargetFolder)) {
    $folderName = $TargetFolder.TrimStart('/')
    if ($folderName.Contains('/')) { throw "Create the parent folders of '$TargetFolder' first." }
    Invoke-Ssrs -Method Post -Path '/Folders' -Body @{ Name = $folderName; Path = $TargetFolder } | Out-Null
    Write-Host "Created folder $TargetFolder"
}

# 2. Shared data source. Windows integrated security: each user's own login is used,
#    so the database grants decide what they can see. Subscriptions need stored
#    credentials instead; set those in the web portal, not in this script.
$dataSourcePath = Join-CatalogPath $TargetFolder $dataSourceName
Set-CatalogItem @{
    '@odata.type'       = '#Model.DataSource'
    Name                = $dataSourceName
    Path                = $dataSourcePath
    DataSourceType      = 'SQL'
    ConnectionString    = "Data Source=$SqlServer;Initial Catalog=$Database"
    CredentialRetrieval = 'Integrated'
    IsEnabled           = $true
} | Out-Null
Write-Host "Data source $dataSourcePath -> $SqlServer/$Database"

# 3 and 4. Reports.
foreach ($file in Get-ChildItem -Path $reportsFolder -Filter *.rdl | Sort-Object Name) {
    $reportPath = Join-CatalogPath $TargetFolder $file.BaseName
    $report = Set-CatalogItem @{
        '@odata.type' = '#Model.Report'
        Name          = $file.BaseName
        Path          = $reportPath
        ContentType   = ''
        Content       = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file.FullName))
    }

    Invoke-Ssrs -Method Put -Path "/Reports($($report.Id))/DataSources" -Body @(
        @{ Name = $dataSourceName; IsReference = $true; Path = $dataSourcePath }
    ) | Out-Null
    Write-Host "Report $reportPath (data source -> $dataSourcePath)"
}

Write-Host "Done. Open $ReportPortalUrl and browse to $TargetFolder."
