#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Report.Common.ps1')
. (Join-Path $PSScriptRoot 'Report.Evidence.ps1')
. (Join-Path $PSScriptRoot 'Report.UserDelta.ps1')

#= Test Graph transport accepts only the expected user delta pages
function Invoke-ReportGet {
    param([string]$Uri)
    if ($script:Pages.Count -eq 0) { throw 'Unexpected Graph call.' }
    $next = $script:Pages.Dequeue()
    if ($Uri -cne $next.uri) { throw 'Unexpected Graph URL.' }
    if ($next.Contains('status')) {
        $errorResponse = [Exception]::new('Synthetic Graph HTTP failure.')
        $errorResponse | Add-Member -NotePropertyName Response -NotePropertyValue @{ StatusCode = $next.status }
        throw $errorResponse
    }
    return $next.body
}

$directory = [IO.Directory]::CreateTempSubdirectory('entra-delta-test-').FullName
$script:LogPath = Join-Path $directory 'test.log'
$script:Pages = [Collections.Generic.Queue[hashtable]]::new()
$tenant = [guid]::NewGuid()
$app = [guid]::NewGuid()
$key = [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
$endpoint = 'https://graph.microsoft.com/v1.0/users/delta'
$first = $endpoint + '?$select=id,displayName,userPrincipalName,employeeId,mail'
$next = $endpoint + '?$skiptoken=first'
$bookmark = $endpoint + '?$deltatoken=first'
$updated = $endpoint + '?$deltatoken=updated'
$owner = @{ id = 'owner'; displayName = 'Alex (AZ)'; employeeId = '0065'; userPrincipalName = 'azadma1@example.test' }
$oldContact = @{ id = 'previous'; employeeId = '0065'; userPrincipalName = 'previous@example.test' }
$updatedContact = @{ id = 'regular'; employeeId = '0065'; userPrincipalName = 'alex@example.test'; mail = 'old-address@example.test' }
$newContact = @{ id = 'new'; employeeId = '0065'; userPrincipalName = 'alex.other@example.test'; mail = 'alex.other@example.test' }

try {
    $script:Pages.Enqueue(@{ uri = $first; body = @{ value = @(); '@odata.nextLink' = $next } })
    $script:Pages.Enqueue(@{ uri = $next; body = @{ value = @($owner, $oldContact, $updatedContact); '@odata.deltaLink' = $bookmark } })
    $users = @(Get-ReportDeltaUsers $tenant $app $directory $key)
    if ($users.Count -ne 3 -or $script:Pages.Count) { throw 'Initial user catalog was incomplete.' }
    $state = Get-Item -LiteralPath (Join-Path $directory "users-v1-$tenant-$app.bin")
    if ([IO.File]::ReadAllText($state.FullName).Contains('example.test')) { throw 'Workload cache contains plaintext.' }
    $script:Pages.Enqueue(@{ uri = $bookmark; body = @{ value = @(
        @{ id = 'previous'; '@removed' = @{ reason = 'deleted' } }, @{ id = 'regular'; mail = $null }, $newContact
    ); '@odata.deltaLink' = $updated } })
    $users = @(Get-ReportDeltaUsers $tenant $app $directory $key)
    if ($users.Count -ne 3 -or $script:Pages.Count -or 'previous' -in $users.id) { throw 'Incremental user catalog did not merge changes.' }
    $ownerEvidence = @{ id = 'owner'; userPrincipalName = 'azadma1@example.test'; type = 'user' }
    $report = @{ applications = @(@{ owners = @($ownerEvidence) }); ruleConfiguration = @{ rules = @{ ownerUpnPrefix = @('azadma') } } }
    Add-OwnerContactEvidence $report $users
    if ((Get-Str $ownerEvidence 'userEmail') -ne $newContact.mail -or (Get-Str $ownerEvidence 'contactMatchStatus') -ne 'MULTIPLE_MATCHES') {
        throw 'Contact matching missed an updated email or reused a cleared email.'
    }
    $hashBefore = (Get-FileHash -LiteralPath $state.FullName).Hash
    $script:Pages.Enqueue(@{ uri = $updated; body = @{ value = @($newContact); '@odata.nextLink' = $next } })
    $script:Pages.Enqueue(@{ uri = $next; status = 403 })
    try { Get-ReportDeltaUsers $tenant $app $directory $key | Out-Null; throw 'Expected user delta failure.' }
    catch { if ($_ -notmatch 'HTTP 403') { throw } }
    if ((Get-FileHash -LiteralPath $state.FullName).Hash -ne $hashBefore) { throw 'A partial refresh replaced the previous cache.' }
    $script:Pages.Enqueue(@{ uri = $updated; status = 410 })
    $script:Pages.Enqueue(@{ uri = $first; body = @{ value = @(); '@odata.deltaLink' = $bookmark } })
    if (@(Get-ReportDeltaUsers $tenant $app $directory $key).Count) { throw 'Expired bookmark recovery retained old users.' }
    Add-OwnerContactEvidence @{ applications = @() } @()
    $script:Pages.Enqueue(@{ uri = $first; body = @{ value = @($owner); '@odata.deltaLink' = $bookmark } })
    $null = Get-ReportDeltaUsers $tenant $app $directory
    $script:Pages.Enqueue(@{ uri = $bookmark; body = @{ value = @(); '@odata.deltaLink' = $updated } })
    if (@(Get-ReportDeltaUsers $tenant $app $directory).Count -ne 1 -or $script:Pages.Count) { throw 'Local cache did not resume.' }
    Write-Host 'User delta verified. Two Graph pages cold and one warm, with matching, expiry recovery, and encrypted workload state.'
} finally {
    Get-ChildItem -LiteralPath $directory -File | Remove-Item
    Remove-Item -LiteralPath $directory
}
