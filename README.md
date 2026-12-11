# Entra Apps Reports

## Report rules

[config/production.json](config/production.json) controls the report label, checks and exceptions.

| Setting | What it controls |
| --- | --- |
| `tenantDisplayName` | Tenant label shown in the report. |
| `ownerUpnPrefix` | Admin owner sign-in prefix. Defaults to `azadmu`. |
| `minimumEnterpriseAdminOwners`, `minimumRegistrationAdminOwners` | Minimum admin owners on the enterprise application and app registration, respectively. Both default to `1`. |
| `requireMatchingOwners` | Compares the two owner lists for review. Defaults to `true`. |
| `requireNotes`, `requireAssignment` | Check enterprise application Notes and require at least one assignment with assignment enforcement enabled. Both default to `true`. |
| `requireRedirectUris`, `allowLocalhostHttp` | Validate configured redirect URLs and allow loopback HTTP. Both default to `true`. |
| `checkImplicitFlow` | Warn about implicit token issuance. Defaults to `true`. |
| `maxSecretLifetimeDays`, `maxCertificateLifetimeDays`, `credentialWarningDays` | Set maximum lifetimes for secrets and certificates and the expiry warning window. Defaults are `90`, `365` and `30` days. |
| `disabledChecks` | Skip checks across all applications by rule ID, for example `["Assignments"]`. |
| `exclusions` | Skip checks for a single application. Each entry has the application client ID (`appId`), rule IDs (`checks`) and a `reason`. Use `["*"]` to skip every check for that app. |

## Check wording

The JSON files in [config/remediation](config/remediation) define each check's `title` and its `summary` and `actions` for applicable `FAIL`, `WARN` or `UNKNOWN` results. The report requires all 10 files. Keep their filenames and result sections when editing the wording.

[Full configuration reference](config/README.md)
