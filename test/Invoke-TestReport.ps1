#requires -Version 7.0
<#
.SYNOPSIS
Runs the local report with the app credentials in config.local.json.
#>
[CmdletBinding()]
param([switch]$FullScan)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testConfigPath = Join-Path $PSScriptRoot 'config.local.json'
if (-not (Test-Path -LiteralPath $testConfigPath -PathType Leaf)) {
    [IO.File]::Copy((Join-Path $PSScriptRoot 'config.example.json'), $testConfigPath)
    throw "Created $testConfigPath. Fill in the tenant ID, app client ID, and client secret value, then run again."
}
try { $settings = Get-Content -LiteralPath $testConfigPath -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate }
catch { throw 'test/config.local.json contains invalid JSON. Correct it and run again.' }
if ($settings -isnot [System.Collections.IDictionary]) { throw 'test/config.local.json must contain a JSON object.' }

$scripts = Join-Path $PSScriptRoot '../scripts'
. (Join-Path $scripts 'Report.Common.ps1')
Assert-ReportPrerequisites
$reportConfigPath = Join-Path $PSScriptRoot '../config/production.json'
$deployment = Read-ReportDeployment $reportConfigPath -TenantId (Get-Str $settings 'tenantId') -ClientId (Get-Str $settings 'clientId')
$tenantId = ([guid]$deployment.tenantId).ToString()
$clientId = ([guid]$deployment.clientId).ToString()
$secretValue = Get-Val $settings 'clientSecret'
if ($secretValue -isnot [string] -or [string]::IsNullOrWhiteSpace($secretValue)) { throw 'Enter the client secret value in test/config.local.json.' }
$credential = [pscredential]::new($clientId, (ConvertTo-SecureString $secretValue -AsPlainText -Force))
$secretValue = $null
$settings = $null

if (-not (Get-Module -ListAvailable Microsoft.Graph.Authentication)) { throw 'Install Microsoft.Graph.Authentication with Install-Module Microsoft.Graph.Authentication -Scope CurrentUser.' }
Import-Module Microsoft.Graph.Authentication

Write-Host "Running the report for tenant $tenantId with app $clientId." -ForegroundColor Cyan
try {
    Connect-MgGraph -TenantId $tenantId -ClientSecretCredential $credential -Environment Global -ContextScope Process -NoWelcome
    if ((Get-Str (Get-MgContext) 'AuthType') -ne 'AppOnly') { throw 'The test runner requires app-only Graph authentication.' }
    $outputDirectory = Join-Path $PSScriptRoot '../reports/test'
    $cache = @{}
    if (-not $FullScan) { $cache['UserCacheDirectory'] = Join-Path $PSScriptRoot 'cache' }
    & (Join-Path $scripts 'Export-EntraAppsReport.ps1') -ConfigPath $reportConfigPath -TenantId $tenantId -ClientId $clientId -OutputDirectory $outputDirectory @cache
} finally {
    if (Get-MgContext) { Disconnect-MgGraph | Out-Null }
}
