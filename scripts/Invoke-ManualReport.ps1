#requires -Version 7.0
<#
.SYNOPSIS
Runs the report locally with delegated, read-only Microsoft Graph access.
.EXAMPLE
./Invoke-ManualReport.ps1 -TenantId '11111111-1111-4111-8111-111111111111' -UseDeviceCode
#>
[CmdletBinding()]
param(
    [string]$TenantId,
    [switch]$UseDeviceCode
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Report.Common.ps1')
Assert-ReportPrerequisites

if (-not $TenantId) { $TenantId = Read-Host 'Enter the Entra directory (tenant) ID you want to test' }
$expectedTenantId = [guid]::Empty
if (-not [guid]::TryParse($TenantId, [ref]$expectedTenantId) -or $expectedTenantId -eq [guid]::Empty) { throw 'Enter a valid Entra directory (tenant) ID.' }

if (-not (Get-Module -ListAvailable Microsoft.Graph.Authentication)) { throw 'Install Microsoft.Graph.Authentication with Install-Module Microsoft.Graph.Authentication -Scope CurrentUser.' }
Import-Module Microsoft.Graph.Authentication

Write-Host "Sign in to tenant $expectedTenantId with your Entra user account." -ForegroundColor Cyan
try {
    Connect-MgGraph -TenantId $expectedTenantId.ToString() -Environment Global -Scopes 'Application.Read.All','User.Read.All' -ContextScope Process -UseDeviceCode:$UseDeviceCode -NoWelcome
    $context = Get-MgContext
    if ((Get-Str $context 'AuthType') -ne 'Delegated') { throw 'The manual runner requires delegated Graph sign-in.' }
    Write-Host ('Signed in as {0}.' -f (Get-Str $context 'Account')) -ForegroundColor Green
    $outputDirectory = Join-Path $PSScriptRoot '../reports/manual'
    & (Join-Path $PSScriptRoot 'Export-EntraAppsReport.ps1') -TenantId $expectedTenantId.ToString() -ClientId (Get-Str $context 'ClientId') -OutputDirectory $outputDirectory
} finally {
    if (Get-MgContext) { Disconnect-MgGraph | Out-Null }
}
