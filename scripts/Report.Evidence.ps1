Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#= Optional evidence never masquerades as an empty successful query
function Get-OptionalEvidence {
    param([string]$Uri, [System.Collections.IDictionary]$EvidenceCache)
    if ($null -ne $EvidenceCache -and $EvidenceCache.Contains($Uri)) { return Get-Val $EvidenceCache $Uri }
    try {
        $items = @(Invoke-MgGetAll $Uri)
        return [ordered]@{ status = 'AVAILABLE'; items = $items; reason = $null }
    }
    catch {
        $status = Get-Val (Get-Val $_.Exception 'Response') 'StatusCode'
        return [ordered]@{ status = 'UNAVAILABLE'; items = @(); reason = ("Graph query failed (HTTP {0}); access, licensing or endpoint support must be checked." -f $status) }
    }
}

#= Collect every regular-account mail address tied to an owner
function Set-OwnerContactEvidence {
    param([System.Collections.IDictionary]$Owner, $ById, $ByEmployee, [string[]]$OwnerUpnPrefixes)
    $Owner['userEmail'] = $null; $Owner['contactUserId'] = $null; $Owner['contactUserPrincipalName'] = $null
    $Owner['employeeId'] = $null; $Owner['contactMatchStatus'] = 'NOT_APPLICABLE'
    $ownerId = Get-Str $Owner 'id'
    $user = Get-Val $ById $ownerId
    if ($null -eq $user) {
        if ((Get-Str $Owner '@odata.type') -eq '#microsoft.graph.user') { $Owner['contactMatchStatus'] = 'OWNER_USER_NOT_FOUND' }
        return
    }
    foreach ($key in @('displayName','userPrincipalName','employeeId')) {
        $Owner[$key] = Get-Val $user $key
    }
    $Owner['@odata.type'] = '#microsoft.graph.user'
    $upn = Get-Str $user 'userPrincipalName'
    $mail = Get-Str $user 'mail'
    $employeeId = Get-Str $user 'employeeId'
    $matches = @(if (-not [string]::IsNullOrWhiteSpace($employeeId)) {
        Get-Val $ByEmployee $employeeId | Where-Object { $null -ne $_ -and (Get-Str $_ 'id') -ne $ownerId }
    })
    if (-not [string]::IsNullOrWhiteSpace($upn) -and -not (Test-AdminOwnerUpn $upn $OwnerUpnPrefixes) -and -not [string]::IsNullOrWhiteSpace($mail)) {
        $matches += $user
    }
    if (-not $matches.Count) {
        $Owner['contactMatchStatus'] = if ([string]::IsNullOrWhiteSpace($employeeId)) { 'MISSING_EMPLOYEE_ID' } else { 'NO_REGULAR_ACCOUNT' }
        return
    }
    if ($matches.Count -eq 1) {
        $Owner['contactUserId'] = Get-Str $matches[0] 'id'
        $Owner['contactUserPrincipalName'] = Get-Str $matches[0] 'userPrincipalName'
    }
    $emails = @($matches | ForEach-Object { Get-Str $_ 'mail' } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    if (-not $emails.Count) { $Owner['contactMatchStatus'] = 'MISSING_USER_EMAIL'; return }
    $Owner['userEmail'] = $emails -join '; '
    $Owner['contactMatchStatus'] = if ($matches.Count -gt 1) { 'MULTIPLE_MATCHES' } else { 'MATCHED' }
}

#= Supplement the core inventory using read-only Graph evidence
function Add-ExtendedEvidence {
    param(
        [System.Collections.IDictionary]$Report,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Registrations,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Principals,
        [System.Collections.IDictionary]$EvidenceCache,
        [AllowEmptyCollection()][object[]]$OwnerUsers
    )
    Write-ReportLog 'Collecting app registration and permission evidence.'
    Write-ReportLog ('Reusing {0} registrations from the initial inventory; no second registration download.' -f $Registrations.Count)
    Write-ReportLog ('Reusing {0} service principals from the initial catalog; no second catalog download.' -f $Principals.Count)
    $principalIndex = @{}
    foreach ($principal in $principals) {
        $principalIndex[(Get-Str $principal 'id')] = $principal
    }
    $registrationIndex = @{}
    $index = 0
    foreach ($registration in $registrations) {
        $index++; Write-CollectionProgress 'Registration owners and federation' $index $registrations.Count (Get-Str $registration 'displayName')
        $registrationIndex[(Get-Str $registration 'appId')] = Get-RegistrationEvidence $registration $EvidenceCache
    }
    Write-Progress -Id 1 -Activity 'Registration owners and federation' -Completed
    $Report['registrations'] = @($registrationIndex.Values)
    $index = 0
    foreach ($app in @(Get-Val $Report 'applications')) {
        $index++; Write-CollectionProgress 'Application permissions and evidence' $index @(Get-Val $Report 'applications').Count (Get-Str $app 'displayName')
        Add-AppEvidence $app $principalIndex $registrationIndex $EvidenceCache
    }
    Write-Progress -Id 1 -Activity 'Application permissions and evidence' -Completed
    Add-DirectoryRoleEvidence $Report
    Add-OwnerContactEvidence $Report $OwnerUsers
    $Report['schemaVersion'] = '2.0'
    $Report['evidenceCollectedAtUtc'] = [DateTimeOffset]::UtcNow.ToString('o')
}

#= Read active directory role assignments once and retain only application principals
function Add-DirectoryRoleEvidence {
    param([System.Collections.IDictionary]$Report)
    Write-ReportLog 'Reading active Entra directory roles for application principals (no sign-in logs).'
    $evidence = Get-OptionalEvidence 'https://graph.microsoft.com/v1.0/roleManagement/directory/roleAssignments?$expand=roleDefinition'
    $byPrincipal = @{}
    foreach ($assignment in @((Get-Val $evidence 'items'))) {
        $id = Get-Str $assignment 'principalId'
        if (-not $id) { continue }
        if (-not $byPrincipal.ContainsKey($id)) { $byPrincipal[$id] = [Collections.Generic.List[object]]::new() }
        $byPrincipal[$id].Add($assignment)
    }
    foreach ($app in @((Get-Val $Report 'applications'))) {
        $items = @((Get-Val $byPrincipal (Get-Str $app 'servicePrincipalId')) | Where-Object { $null -ne $_ })
        $app['directoryRoles'] = @{ status = Get-Str $evidence 'status'; reason = Get-Str $evidence 'reason'; items = $items }
    }
    $Report['directoryRoleCoverage'] = @{ status = Get-Str $evidence 'status'; reason = Get-Str $evidence 'reason'; scope = 'Direct active Entra directory role assignments to service principals; excludes inherited group roles, PIM eligibility and Azure RBAC.' }
    if ((Get-Str $evidence 'status') -eq 'UNAVAILABLE') { Write-ReportLog 'Directory role evidence unavailable. RoleManagement.Read.Directory is required; report collection continues.' Yellow }
}

#= Match owner accounts to regular accounts using employee IDs without guessing recipients
function Add-OwnerContactEvidence {
    param([System.Collections.IDictionary]$Report, [AllowEmptyCollection()][object[]]$Users)
    if ($null -eq $Users) {
        Write-ReportLog 'Loading user names, employee IDs and mail addresses once for owner contact matching.'
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $Users = @(Invoke-MgGetAll 'https://graph.microsoft.com/v1.0/users?$top=999&$select=id,displayName,userPrincipalName,employeeId,mail')
        Write-ReportLog ('User directory full scan: {0} users in {1:0.00}s.' -f $Users.Count, $timer.Elapsed.TotalSeconds) Green
    }
    $byId = @{}; $byEmployee = @{}
    $prefixes = @(Get-Val (Get-Val (Get-Val $Report 'ruleConfiguration') 'rules') 'ownerUpnPrefix')
    foreach ($user in $users) {
        $byId[(Get-Str $user 'id')] = $user
        $employeeId = Get-Str $user 'employeeId'; $upn = Get-Str $user 'userPrincipalName'
        if ([string]::IsNullOrWhiteSpace($employeeId) -or [string]::IsNullOrWhiteSpace($upn)) { continue }
        if (Test-AdminOwnerUpn $upn $prefixes) { continue }
        if (-not $byEmployee.ContainsKey($employeeId)) { $byEmployee[$employeeId] = [Collections.Generic.List[object]]::new() }
        $byEmployee[$employeeId].Add($user)
    }
    $owners = @(@((Get-Val $Report 'applications')) | ForEach-Object { Get-Val $_ 'owners' })
    $owners += @(@((Get-Val $Report 'registrations')) | ForEach-Object { Get-Val (Get-Val $_ 'owners') 'items' })
    foreach ($owner in $owners) {
        if ($null -ne $owner) { Set-OwnerContactEvidence $owner $byId $byEmployee $prefixes }
    }
    Write-ReportLog ('Owner contact matching completed using {0} user records; the user catalog is not saved in the report.' -f $users.Count) Green
}

#= Registration evidence excludes credential values
function Get-RegistrationEvidence {
    param($Registration, [System.Collections.IDictionary]$EvidenceCache)
    $id = Get-Str $Registration 'id'
    $result = [ordered]@{}
    foreach ($key in @('id','appId','displayName','description','signInAudience','publisherDomain','createdDateTime','web','spa','publicClient','identifierUris','optionalClaims','groupMembershipClaims','api','appRoles','requiredResourceAccess','info','tags')) {
        $result[$key] = Get-Val $Registration $key
    }
    $result['owners'] = Get-ExpandedOwnerEvidence $Registration
    if ($null -eq $result['owners']) { $result['owners'] = Get-OptionalEvidence ("https://graph.microsoft.com/v1.0/applications/{0}/owners?`$select=id,displayName,userPrincipalName" -f $id) $EvidenceCache }
    $result['credentials'] = @(Get-CredentialSummary $Registration 'AppRegistration')
    $result['federatedIdentityCredentials'] = Get-OptionalEvidence ("https://graph.microsoft.com/v1.0/applications/{0}/federatedIdentityCredentials" -f $id) $EvidenceCache
    $manifest = [ordered]@{}
    foreach ($key in $Registration.Keys) {
        if ($key -notin @('owners','passwordCredentials','keyCredentials') -and -not $key.StartsWith('@odata.') -and -not $key.StartsWith('owners@')) { $manifest[$key] = Get-Val $Registration $key }
    }
    $manifest['passwordCredentials'] = @(Get-Val $Registration 'passwordCredentials' | ForEach-Object { @{ keyId = Get-Str $_ 'keyId'; displayName = Get-Str $_ 'displayName'; startDateTime = Get-Str $_ 'startDateTime'; endDateTime = Get-Str $_ 'endDateTime' } })
    $manifest['keyCredentials'] = @(Get-Val $Registration 'keyCredentials' | ForEach-Object { @{ keyId = Get-Str $_ 'keyId'; displayName = Get-Str $_ 'displayName'; startDateTime = Get-Str $_ 'startDateTime'; endDateTime = Get-Str $_ 'endDateTime'; type = Get-Str $_ 'type'; usage = Get-Str $_ 'usage' } })
    $result['manifest'] = $manifest
    $result['isFallbackPublicClient'] = Get-Val $Registration 'isFallbackPublicClient'
    return $result
}

#= Enrich an application with permissions evidence
function Add-AppEvidence {
    param([System.Collections.IDictionary]$App, $PrincipalIndex, $RegistrationIndex, [System.Collections.IDictionary]$EvidenceCache)
    $id = Get-Str $App 'servicePrincipalId'
    $appId = Get-Str $App 'appId'
    $principal = Get-Val $PrincipalIndex $id
    foreach ($key in @('appOwnerOrganizationId','publisherName','servicePrincipalType','appRoles','oauth2PermissionScopes','description','notes','homepage','tags','info')) {
        $App[$key] = Get-Val $principal $key
    }
    $App['registration'] = Get-Val $RegistrationIndex $appId
    $App['microsoftOwned'] = Test-MicrosoftOwnedPrincipal $principal
    $App['applicationPermissionGrants'] = Get-ApplicationPermissionEvidence $id $PrincipalIndex $EvidenceCache
    $App['scopeNote'] = 'Catalog observation; apply the supplied SSO requirements only after confirming this is an in-scope production SSO application. Platform/resource apps may legitimately differ.'
}

#= Resolve granted application permission names against resource roles
function Get-ApplicationPermissionEvidence {
    param([string]$PrincipalId, $PrincipalIndex, [System.Collections.IDictionary]$EvidenceCache)
    $evidence = Get-OptionalEvidence ("https://graph.microsoft.com/v1.0/servicePrincipals/{0}/appRoleAssignments?`$select=id,appRoleId,resourceId,resourceDisplayName,principalId" -f $PrincipalId) $EvidenceCache
    foreach ($grant in @(Get-Val $evidence 'items')) {
        Set-PermissionName $grant $PrincipalIndex
    }
    return $evidence
}

#= Permission role name enrichment without additional Graph reads
function Set-PermissionName {
    param([System.Collections.IDictionary]$Grant, $PrincipalIndex)
    $resource = Get-Val $PrincipalIndex (Get-Str $Grant 'resourceId')
    $roleId = Get-Str $Grant 'appRoleId'
    $role = @((Get-Val $resource 'appRoles') | Where-Object { (Get-Str $_ 'id') -eq $roleId }) | Select-Object -First 1
    $Grant['permission'] = Get-Str $role 'value'
    $Grant['permissionDisplayName'] = Get-Str $role 'displayName'
}
