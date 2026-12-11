Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#= Read editable check wording once per report and reject incomplete guidance
function Read-ReportRemediation {
    param([string]$Directory = (Join-Path $PSScriptRoot '../config/remediation'))
    $catalog = @{}
    $knownRules = (Get-ReportRuleConfiguration @{}).rules
    $required = [ordered]@{ Assignments = @('FAIL','UNKNOWN'); RedirectUriSecurity = @('FAIL'); CredentialDates = @('FAIL','WARN','UNKNOWN'); FederatedCredentials = @('UNKNOWN'); ClientSecrets = @('WARN'); ImplicitFlow = @('WARN','UNKNOWN'); OwnersMatch = @('WARN','UNKNOWN'); EnterpriseAdminOwner = @('FAIL','UNKNOWN'); RegistrationAdminOwner = @('FAIL','UNKNOWN'); Notes = @('WARN') }
    foreach ($rule in $required.Keys) {
        $path = Join-Path $Directory ($rule + '.json')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing remediation configuration: $path." }
        $entry = Get-Content -LiteralPath $path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($entry -isnot [Collections.IDictionary] -or $entry['title'] -isnot [string] -or [string]::IsNullOrWhiteSpace($entry['title'])) { throw "Remediation $rule requires a nonempty title." }
        foreach ($status in $required[$rule]) {
            if (-not $entry.Contains($status)) { throw "Missing remediation configuration for $rule/$status in $path." }
        }
        $null = Expand-ReportRemediationText $entry['title'] $knownRules
        foreach ($key in $entry.Keys) {
            if ($key -notin @('title','FAIL','WARN','UNKNOWN')) { throw "Unknown remediation field '$key' in $rule." }
            if ($key -eq 'title') { continue }
            $message = $entry[$key]
            if ($message -isnot [Collections.IDictionary] -or $message['summary'] -isnot [string] -or [string]::IsNullOrWhiteSpace($message['summary']) -or $message['actions'] -isnot [array] -or -not $message['actions'].Count) { throw "Remediation $rule/$key requires a summary and nonempty actions array." }
            $null = Expand-ReportRemediationText $message['summary'] $knownRules
            foreach ($field in $message.Keys) {
                if ($field -notin @('summary','actions')) { throw "Unknown remediation field '$field' in $rule/$key." }
            }
            foreach ($action in $message['actions']) {
                if ($action -isnot [string] -or [string]::IsNullOrWhiteSpace($action)) { throw "Remediation $rule/$key actions must be nonempty strings." }
                $null = Expand-ReportRemediationText $action $knownRules
            }
        }
        $catalog[$rule] = $entry
    }
    return $catalog
}

#= Substitute policy values as plain text without evaluating configuration as code
function Expand-ReportRemediationText {
    param([string]$Text, $Rules)
    foreach ($match in [regex]::Matches($Text, '\{\{([A-Za-z][A-Za-z0-9]*)\}\}')) {
        $key = $match.Groups[1].Value
        if (-not $Rules.Contains($key)) { throw "Unknown remediation placeholder: $key." }
        $Text = $Text.Replace($match.Value, ((Get-Val $Rules $key) -join ', '))
    }
    return $Text
}

#= Attach configured wording without changing evidence, rule IDs or check results
function Set-ReportRemediation {
    param($App, $Catalog, $Rules)
    foreach ($finding in @((Get-Val $App 'findings')) | Where-Object { $null -ne $_ }) {
        $rule = Get-Str $finding 'rule'; $status = Get-Str $finding 'status'
        $entry = Get-Val $Catalog $rule
        if ($null -eq $entry) { throw "No remediation configuration exists for check $rule." }
        $finding['title'] = Expand-ReportRemediationText (Get-Str $entry 'title') $Rules
        $finding['summary'] = $null; $finding['actions'] = @()
        if ($status -notin @('FAIL','WARN','UNKNOWN')) { continue }
        $message = Get-Val $entry $status
        if ($null -eq $message) { throw "No remediation configuration exists for $rule/$status." }
        $finding['summary'] = Expand-ReportRemediationText (Get-Str $message 'summary') $Rules
        $finding['actions'] = @((Get-Val $message 'actions') | ForEach-Object { Expand-ReportRemediationText $_ $Rules })
    }
}

#= Merge defaults and reject invalid policy settings before collection
function Get-ReportRuleConfiguration {
    param($Config)
    $defaults = [ordered]@{ ownerUpnPrefix = @('azadmu','azadma'); minimumAdminOwners = 1; requireNotes = $true; requireAssignment = $true; requireRedirectUris = $true; allowLocalhostHttp = $true; requireMatchingOwners = $true; checkImplicitFlow = $true; maxSecretLifetimeDays = 90; maxCertificateLifetimeDays = 365; credentialWarningDays = 30 }
    $rules = Get-Val $Config 'rules'
    if ($null -eq $rules) { $rules = @{} }
    if ($null -ne $rules -and $rules -isnot [Collections.IDictionary]) { throw 'rules must be a JSON object.' }
    $normalizedRules = @{}; foreach ($key in $rules.Keys) { $normalizedRules[$key] = $rules[$key] }
    if (-not $normalizedRules.ContainsKey('requireNotes')) {
        if ($normalizedRules.ContainsKey('requireEnterpriseDescription')) { $normalizedRules['requireNotes'] = $normalizedRules['requireEnterpriseDescription'] }
        elseif ($normalizedRules.ContainsKey('requireDescriptions')) { $normalizedRules['requireNotes'] = $normalizedRules['requireDescriptions'] }
    }
    foreach ($key in @('requireEnterpriseDescription','requireRegistrationDescription','requireDescriptions','requireGroupAssignment')) { $normalizedRules.Remove($key) }
    $rules = $normalizedRules
    $defaults['minimumEnterpriseAdminOwners'] = 1; $defaults['minimumRegistrationAdminOwners'] = 1
    foreach ($key in @($rules.Keys)) {
        if ($key -notin @($defaults.Keys)) { throw "Unknown rule setting: $key." }; $defaults[$key] = $rules[$key]
    }
    foreach ($key in @('requireNotes','requireAssignment','requireRedirectUris','allowLocalhostHttp','requireMatchingOwners','checkImplicitFlow')) {
        if ($defaults[$key] -isnot [bool]) { throw "$key must be true or false." }
    }
    foreach ($key in @('minimumAdminOwners','minimumEnterpriseAdminOwners','minimumRegistrationAdminOwners','maxSecretLifetimeDays','maxCertificateLifetimeDays','credentialWarningDays')) {
        if ($defaults[$key] -isnot [int] -and $defaults[$key] -isnot [long]) { throw "$key must be an integer." }; if ($defaults[$key] -lt 1 -or $defaults[$key] -gt 10000) { throw "$key must be between 1 and 10000." }
    }
    if (-not $rules.Contains('minimumEnterpriseAdminOwners')) { $defaults['minimumEnterpriseAdminOwners'] = $defaults['minimumAdminOwners'] }
    if (-not $rules.Contains('minimumRegistrationAdminOwners')) { $defaults['minimumRegistrationAdminOwners'] = $defaults['minimumAdminOwners'] }
    $prefixes = $defaults.ownerUpnPrefix
    if (($prefixes -isnot [string] -and $prefixes -isnot [array]) -or @($prefixes).Count -eq 0) { throw 'ownerUpnPrefix must be a string or a nonempty array of strings.' }
    foreach ($prefix in @($prefixes)) {
        if ($prefix -isnot [string] -or [string]::IsNullOrWhiteSpace($prefix) -or $prefix -match '[\s*?\[\]@]') { throw 'Each ownerUpnPrefix must be a nonempty literal UPN prefix without spaces, @ or wildcards.' }
    }
    $names = @('Assignments','RedirectUriSecurity','CredentialDates','FederatedCredentials','ClientSecrets','ImplicitFlow','OwnersMatch','EnterpriseAdminOwner','RegistrationAdminOwner','Notes')
    $disabled = @((Get-Val $Config 'disabledChecks') | Where-Object { $null -ne $_ -and $_ -notin @('RegistrationDescription','GroupAssignmentsPreferred') } | ForEach-Object { if ($_ -eq 'EnterpriseDescription') { 'Notes' } elseif ($_ -eq 'AssignmentRequired') { 'Assignments' } else { $_ } })
    foreach ($name in $disabled) {
        if ($name -notin $names) { throw "Unknown disabled check: $name." }
    }
    $exclusions = @((Get-Val $Config 'exclusions') | Where-Object { $null -ne $_ } | ForEach-Object {
        $entry = $_; $oldChecks = @((Get-Val $entry 'checks') | Where-Object { $null -ne $_ })
        $checks = @($oldChecks | Where-Object { $_ -notin @('RegistrationDescription','GroupAssignmentsPreferred') } | ForEach-Object { if ($_ -eq 'EnterpriseDescription') { 'Notes' } elseif ($_ -eq 'AssignmentRequired') { 'Assignments' } else { $_ } })
        if ($oldChecks.Count -and -not $checks.Count) { return }
        @{ appId = Get-Str $entry 'appId'; reason = Get-Str $entry 'reason'; checks = $checks }
    })
    foreach ($exclusion in $exclusions) {
        $id = [guid]::Empty; if (-not [guid]::TryParse((Get-Str $exclusion 'appId'), [ref]$id) -or $id -eq [guid]::Empty) { throw 'Each exclusion must have a valid application/client appId.' }
        if ([string]::IsNullOrWhiteSpace((Get-Str $exclusion 'reason'))) { throw 'Each exclusion must have a reason.' }
        $checks = @((Get-Val $exclusion 'checks') | Where-Object { $null -ne $_ })
        if (-not $checks.Count) { throw 'Each exclusion must have checks (use ["*"] for all checks).' }
        foreach ($check in $checks) {
            if ($check -ne '*' -and $check -notin $names) { throw "Unknown excluded check: $check." }
        }
    }
    return @{ rules = $defaults; disabledChecks = $disabled; exclusions = $exclusions }
}

#= Keep exclusions visible and never count excluded checks as passes
function Set-ReportFindingExclusions {
    param($App, $Findings, $Configuration)
    $appId = Get-Str $App 'appId'
    $exclusions = @($Configuration.exclusions | Where-Object { (Get-Str $_ 'appId') -eq $appId })
    $Findings | ForEach-Object {
        $finding = $_; $rule = Get-Str $finding 'rule'
        if ($Configuration.disabledChecks -contains $rule) { $finding['status'] = 'SKIPPED'; $finding['evidence'] = 'Check disabled in configuration.' }
        $matching = @($exclusions | Where-Object { @((Get-Val $_ 'checks')) -contains '*' -or @((Get-Val $_ 'checks')) -contains $rule })
        if ($matching.Count) { $finding['status'] = 'SKIPPED'; $finding['evidence'] = 'Excluded by app ID: ' + (($matching | ForEach-Object { Get-Str $_ 'reason' }) -join '; ') }
    }
}

#= Build automatic checks from collected configuration rather than cached results
function Get-ConfiguredCoreFindings {
    param($App, $Rules)
    $credentials = @((Get-Val $App 'credentials') | Where-Object { $null -ne $_ })
    $credentials | ForEach-Object { Update-ReportCredentialPolicy $_ $Rules }
    $statuses = @($credentials | ForEach-Object { Get-Str $_ 'status' })
    $status = if ($statuses -contains 'FAIL') { 'FAIL' } elseif ($statuses -contains 'UNKNOWN') { 'UNKNOWN' } elseif ($statuses -contains 'WARN') { 'WARN' } elseif ($credentials.Count) { 'PASS' } else { 'NOT_APPLICABLE' }
    $evidence = if ($credentials.Count) { 'Maximum lifetime: secrets {0} days; certificates {1} days. Warning at {2} days remaining. Secret date issues warn; expired or invalid certificate date ranges fail.' -f $Rules.maxSecretLifetimeDays, $Rules.maxCertificateLifetimeDays, $Rules.credentialWarningDays } else { 'No certificate or client-secret metadata exists in the collected application objects.' }
    New-Finding 'CredentialDates' $status $evidence
    $secrets = @($credentials | Where-Object { (Get-Str $_ 'kind') -eq 'passwordCredentials' })
    New-Finding 'ClientSecrets' $(if ($secrets.Count) { 'WARN' } else { 'NOT_APPLICABLE' }) ('Client secrets recorded: {0}. Prefer workload federation where supported. Secret presence and date issues are warnings; certificate date failures remain failures.' -f $secrets.Count)
    $registration = Get-Val $App 'registration'
    $federation = Get-Val $registration 'federatedIdentityCredentials'
    $trusts = @((Get-Val $federation 'items') | Where-Object { $null -ne $_ })
    $status = if ($null -eq $registration -and -not (Get-Val $App 'registrationAvailable')) { 'NOT_APPLICABLE' } elseif ((Get-Str $federation 'status') -ne 'AVAILABLE') { 'UNKNOWN' } elseif ($trusts.Count) { 'PASS' } else { 'NOT_APPLICABLE' }
    $evidence = if ($status -eq 'PASS') { '{0} federated identity credential(s) configured. Workload identity federation supports authentication without stored client secrets. This confirms configuration presence, not runtime use or trust correctness. Existing certificates and secrets are checked separately by CredentialDates.' -f $trusts.Count } elseif ($status -eq 'UNKNOWN') { 'Federated credential evidence is unavailable; configuration presence cannot be verified.' } else { 'No federated identity credentials are configured in the available local registration evidence, or no local registration exists. Federation is optional.' }
    New-Finding 'FederatedCredentials' $status $evidence
    if ($null -ne $registration) {
        $implicit = Get-Val (Get-Val $registration 'web') 'implicitGrantSettings'
        $enabled = (Get-Val $implicit 'enableAccessTokenIssuance') -eq $true -or (Get-Val $implicit 'enableIdTokenIssuance') -eq $true
        $complete = (Get-Val $implicit 'enableAccessTokenIssuance') -is [bool] -and (Get-Val $implicit 'enableIdTokenIssuance') -is [bool]
        $status = if (-not $Rules.checkImplicitFlow) { 'SKIPPED' } elseif ($enabled) { 'WARN' } elseif (-not $complete) { 'UNKNOWN' } else { 'PASS' }
        New-Finding 'ImplicitFlow' $status ('Implicit access-token issuance: {0}; ID-token issuance: {1}. Review enabled implicit issuance; SPA/native platforms should use supported authorization-code and PKCE flows. This is a configuration check, not an authentication test.' -f (Get-Val $implicit 'enableAccessTokenIssuance'), (Get-Val $implicit 'enableIdTokenIssuance'))
    }
    else { New-Finding 'ImplicitFlow' 'NOT_APPLICABLE' 'No local app registration; implicit flow settings are outside this tenant.' }
    if (-not (Get-Str $App 'servicePrincipalId')) { return }
    $assignment = Get-Val $App 'assignmentRequired'
    $assignments = @((Get-Val $App 'assignments') | Where-Object { $null -ne $_ })
    $status = if (-not $Rules.requireAssignment) { 'SKIPPED' } elseif ($null -eq $assignment) { 'UNKNOWN' } elseif ($assignment -eq $true -and $assignments.Count -gt 0) { 'PASS' } else { 'FAIL' }
    New-Finding 'Assignments' $status ('Assignment required: {0}; assignments: {1}; rule enforced: {2}. Requires assignment restriction enabled and at least one assignment. Groups, users and service principals are equally accepted; membership and suitability are not evaluated.' -f $assignment, $assignments.Count, $Rules.requireAssignment)
    $urls = @((Get-Val $App 'redirectUris') | Where-Object { $null -ne $_ })
    $nativeUrls = @((Get-Val (Get-Val $registration 'publicClient') 'redirectUris') | Where-Object { $null -ne $_ })
    $invalid = @($urls | Where-Object { $uri = $null; -not [uri]::TryCreate([string]$_, [UriKind]::Absolute, [ref]$uri) -or ($uri.Scheme -ne 'https' -and -not ($Rules.allowLocalhostHttp -and $uri.Scheme -eq 'http' -and $uri.Host -in @('localhost','127.0.0.1','[::1]')) -and -not ($_ -in $nativeUrls -and $uri.Scheme -notin @('http','https','javascript','data','file','ftp','about','blob'))) })
    $status = if (-not $Rules.requireRedirectUris) { 'SKIPPED' } elseif (-not $urls.Count) { 'NOT_APPLICABLE' } elseif ($invalid.Count) { 'FAIL' } else { 'PASS' }
    $evidence = 'Redirect URLs: {0}; invalid URLs: {1}; localhost HTTP allowed: {2}; rule enforced: {3}.' -f $urls.Count, ($invalid -join ', '), $Rules.allowLocalhostHttp, $Rules.requireRedirectUris
    if ($Rules.requireRedirectUris -and -not $urls.Count) { $evidence += ' No redirect URLs are configured in the collected evidence; redirect security is not applicable. This does not prevent the application from passing.' }
    New-Finding 'RedirectUriSecurity' $status $evidence
}

#= Re-evaluate stored credential metadata against configured date limits
function Update-ReportCredentialPolicy {
    param([System.Collections.IDictionary]$Credential, $Rules)
    $kind = Get-Str $Credential 'kind'
    $limit = if ($kind -eq 'passwordCredentials') { Get-Val $Rules 'maxSecretLifetimeDays' } else { Get-Val $Rules 'maxCertificateLifetimeDays' }
    $start = [DateTimeOffset]::MinValue; $end = [DateTimeOffset]::MinValue
    $valid = [DateTimeOffset]::TryParse((Get-Str $Credential 'startDateTime'), [ref]$start) -and [DateTimeOffset]::TryParse((Get-Str $Credential 'endDateTime'), [ref]$end)
    $Credential['maximumDays'] = $limit; $Credential['daysRemaining'] = $null; $Credential['lifetimeDays'] = $null; $Credential['status'] = 'UNKNOWN'
    if ($valid) {
        $now = [DateTimeOffset]::UtcNow; $days = [Math]::Floor(($end - $now).TotalDays); $lifetime = [Math]::Ceiling(($end - $start).TotalDays)
        $Credential['daysRemaining'] = $days; $Credential['lifetimeDays'] = $lifetime
        $Credential['status'] = if ($end -le $now -or $end -le $start -or $lifetime -gt $limit) { 'FAIL' } elseif ($start -gt $now) { 'WARN' } elseif ($days -le (Get-Val $Rules 'credentialWarningDays')) { 'WARN' } else { 'PASS' }
        if ($kind -eq 'passwordCredentials' -and $Credential['status'] -eq 'FAIL') { $Credential['status'] = 'WARN' }
    }
}

#= Identify configured admin accounts consistently for checks and email matching
function Test-AdminOwnerUpn {
    param([string]$Upn, [string[]]$Prefixes)
    foreach ($prefix in $Prefixes) {
        if ($prefix -and $Upn.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

#= Require at least one human administrator owner using the company UPN convention
function New-AdminOwnerFinding {
    param([string]$Rule, [string]$Label, $Owners, [string]$Availability = 'AVAILABLE', [string[]]$Prefix, [int]$Minimum = 1)
    $items = @($Owners | Where-Object { $null -ne $_ })
    $admins = @($items | Where-Object { (Get-Str $_ '@odata.type') -eq '#microsoft.graph.user' -and (Test-AdminOwnerUpn (Get-Str $_ 'userPrincipalName') $Prefix) })
    $unknown = @($items | Where-Object { ((Get-Str $_ '@odata.type') -eq '#microsoft.graph.user' -or -not (Get-Str $_ '@odata.type')) -and [string]::IsNullOrWhiteSpace((Get-Str $_ 'userPrincipalName')) })
    $status = if ($Availability -ne 'AVAILABLE') { 'UNKNOWN' } elseif ($admins.Count -ge $Minimum) { 'PASS' } elseif ($unknown.Count) { 'UNKNOWN' } else { 'FAIL' }
    $evidence = "$Label requires at least $Minimum user owner(s) whose UPN starts with an allowed prefix ($($Prefix -join ', ')). Matching admin owners: $($admins.Count); total owners: $($items.Count)."
    if ($status -eq 'UNKNOWN') { $evidence += ' Owner evidence or UPN is unavailable; collect again with directory read access to verify.' }
    return New-Finding $Rule $status $evidence
}

#= Require portal-editable SPN Notes without prescribing standard wording
function New-NotesFinding {
    param($Object, [bool]$Required = $true)
    $status = if (-not $Required) { 'SKIPPED' } elseif ([string]::IsNullOrWhiteSpace((Get-Str $Object 'notes'))) { 'WARN' } else { 'PASS' }
    $evidence = if ($status -eq 'WARN') { 'Enterprise application / SPN Notes are empty. Fill in Properties > Notes in the Entra portal.' } else { 'Enterprise application / SPN Notes are populated. No standard wording requirement is applied.' }
    if (-not $Required) { $evidence = 'Notes check disabled in configuration.' }
    return New-Finding 'Notes' $status $evidence
}

#= Report owner-list differences without affecting approval
function New-OwnerMatchFinding {
    param($App, [bool]$Required = $true)
    if (-not $Required) { return New-Finding 'OwnersMatch' 'SKIPPED' 'Owner matching disabled in configuration.' }
    $registration = Get-Val $App 'registration'
    if (-not (Get-Str $App 'servicePrincipalId') -or $null -eq $registration) { return New-Finding 'OwnersMatch' 'NOT_APPLICABLE' 'Both a local registration and SPN are required for owner comparison.' }
    $registrationOwners = Get-Val $registration 'owners'
    $availability = Get-Str $App 'ownerEvidenceStatus'
    if (($availability -and $availability -ne 'AVAILABLE') -or (Get-Str $registrationOwners 'status') -ne 'AVAILABLE') { return New-Finding 'OwnersMatch' 'UNKNOWN' 'Informational only: owner evidence is unavailable; owner lists cannot be compared. This does not affect the application result.' }
    $unresolved = @(@(Get-Val $App 'owners') + @(Get-Val $registrationOwners 'items') | Where-Object { $null -ne $_ -and -not (Get-Str $_ 'id') })
    if ($unresolved.Count) { return New-Finding 'OwnersMatch' 'UNKNOWN' 'Informational only: one or more owner object IDs are missing; owner lists cannot be compared. This does not affect the application result.' }
    $left = @((Get-Val $App 'owners') | Where-Object { $null -ne $_ } | ForEach-Object { Get-Str $_ 'id' } | Sort-Object -Unique)
    $right = @((Get-Val $registrationOwners 'items') | Where-Object { $null -ne $_ } | ForEach-Object { Get-Str $_ 'id' } | Sort-Object -Unique)
    $missing = @($left | Where-Object { $_ -notin $right }) + @($right | Where-Object { $_ -notin $left })
    $status = if (-not $left.Count -and -not $right.Count -or $missing.Count) { 'WARN' } else { 'PASS' }
    return New-Finding 'OwnersMatch' $status ('Informational only: SPN owners: {0}; registration owners: {1}; nonmatching owner IDs: {2}. Compares all owner object IDs, not only admin accounts. Does not affect the application result or severity; admin-owner requirements are checked separately.' -f $left.Count, $right.Count, ($missing -join ', '))
}

#= Replace obsolete checks and evaluate each object separately
function Update-AppGovernance {
    param([System.Collections.IDictionary]$App, $Configuration = (Get-ReportRuleConfiguration @{}))
    $rules = @('Assignments','AssignmentRequired','RedirectUriSecurity','CredentialDates','FederatedCredentials','ClientSecrets','ImplicitFlow','OwnersMatch','GroupAssignmentsPreferred','TwoHumanOwners','ProtocolConfirmation','AuthenticationAndClaims','SamlVerificationAndEncryption','OperationsAndDocumentation','EnterpriseAdminOwner','RegistrationAdminOwner','Notes','EnterpriseDescription','RegistrationDescription')
    $findings = [Collections.Generic.List[object]]::new()
    @((Get-Val $App 'findings')) | Where-Object { $null -ne $_ -and (Get-Str $_ 'rule') -notin $rules } | ForEach-Object { $findings.Add($_) }
    $policy = $Configuration.rules
    @(Get-ConfiguredCoreFindings $App $policy) | ForEach-Object { $findings.Add($_) }
    $findings.Add((New-OwnerMatchFinding $App $policy.requireMatchingOwners))
    if (Get-Str $App 'servicePrincipalId') {
        $availability = Get-Str $App 'ownerEvidenceStatus'; if (-not $availability) { $availability = 'AVAILABLE' }
        $findings.Add((New-AdminOwnerFinding 'EnterpriseAdminOwner' 'Enterprise application / SPN' (Get-Val $App 'owners') $availability $policy.ownerUpnPrefix $policy.minimumEnterpriseAdminOwners))
        $findings.Add((New-NotesFinding $App $policy.requireNotes))
    }
    $registration = Get-Val $App 'registration'
    if ($null -ne $registration) {
        $owners = Get-Val $registration 'owners'; $availability = Get-Str $owners 'status'
        $findings.Add((New-AdminOwnerFinding 'RegistrationAdminOwner' 'App registration' (Get-Val $owners 'items') $availability $policy.ownerUpnPrefix $policy.minimumRegistrationAdminOwners))
    }
    else {
        $status = if (Get-Val $App 'registrationAvailable') { 'UNKNOWN' } else { 'NOT_APPLICABLE' }
        $findings.Add((New-Finding 'RegistrationAdminOwner' $status 'No local app registration evidence. An external home-tenant registration cannot be checked from this tenant.'))
    }
    Set-ReportFindingExclusions $App $findings $Configuration
    $App['findings'] = $findings.ToArray()
    $statuses = @($findings | Where-Object { (Get-Str $_ 'rule') -ne 'OwnersMatch' } | ForEach-Object { Get-Str $_ 'status' })
    if ($App.Contains('manualValidationRequired')) { $App.Remove('manualValidationRequired') }
    if ($App.Contains('delegatedConsentGrants')) { $App.Remove('delegatedConsentGrants') }
    $App['status'] = if ($statuses -contains 'FAIL') { 'FAIL' } elseif ($statuses -contains 'UNKNOWN') { 'UNKNOWN' } elseif ($statuses -contains 'WARN') { 'WARN' } elseif ($statuses -contains 'PASS') { 'PASS' } elseif ($statuses -contains 'SKIPPED') { 'SKIPPED' } else { 'UNKNOWN' }
}

#= Apply the same checks to saved evidence, enterprise apps and standalone registrations
function Update-ReportGovernance {
    param([System.Collections.IDictionary]$Report)
    $configuration = Get-ReportRuleConfiguration (Get-Val $Report 'ruleConfiguration')
    $Report['ruleConfiguration'] = $configuration
    if ($Report.Contains('tenantEvidence')) { $Report.Remove('tenantEvidence') }
    @((Get-Val $Report 'applications')) | Where-Object { $null -ne $_ } | ForEach-Object { Update-AppGovernance $_ $configuration }
    @((Get-Val $Report 'registrations')) | Where-Object { $null -ne $_ } | ForEach-Object {
        $app = @{ appId = Get-Val $_ 'appId'; registration = $_; credentials = Get-Val $_ 'credentials'; findings = @() }; Update-AppGovernance $app $configuration
        $_['findings'] = $app.findings; $_['status'] = $app.status
    }
}
