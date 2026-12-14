# Entra Apps Reports

Read-only configuration checks for Entra enterprise applications and app registrations.

## How to use it

1. In GitHub, open **Actions → Entra application report → Run workflow** and select `main`.
2. Open **Open the interactive report** in the run summary. For an offline copy, select **Download HTML report and JSON data**, extract the archive, and open `report.html`.
3. Select a count in **Results by check** to filter applications. Open an application to see its findings, evidence, and suggested fixes.
4. To export, open **View → Excel → Copy to Excel**. Format column **J** (`EmployeeId`) as **Text** to retain leading zeros, then paste into **A1**. Each **Fail** column contains that check's details. Use **Text Filters → Begins With → FAIL** on the check you want.

`UserEmail` lists matching regular-account addresses separated by semicolons, or `Not found` when no address is available.

### Test locally on Windows

Open the `test` folder and run [Run-TestReport.bat](test/Run-TestReport.bat) once to create `config.local.json`. Fill in `tenantId`, `clientId`, and `clientSecret` using the secret **value** from the app registration. Git ignores `config.local.json`. The runner needs PowerShell 7, `Microsoft.Graph.Authentication`, and an app with the Graph application permissions listed below. [Microsoft Graph app authentication](https://learn.microsoft.com/en-us/powershell/module/microsoft.graph.authentication/connect-mggraph?view=graph-powershell-1.0)

Run the batch file again and open `reports/test/report.html`. The same folder also contains `report.json` and `mail-findings.json`. The local run uses the report rules in `config/production.json` and tests the collector and exports. GitHub verifies workload identity federation separately.

The first run builds the user directory cache in the Git-ignored `test/cache` folder. Later runs fetch user changes from the saved bookmark. Run `test\Run-TestReport.bat -FullScan` to bypass the cache for one run. The console logs the user scan time.

## Report identity and permissions

GitHub Actions uses a dedicated Entra service principal (SPN) through workload identity federation. The workflow reads these GitHub Actions variables or secrets. Secrets take priority if both are set.

| Setting | Value |
| --- | --- |
| `AZURE_TENANT_ID` | Directory (tenant) ID of the tenant being reported on. |
| `AZURE_CLIENT_ID` | Application (client) ID from the report reader's app registration. The SPN object ID is a separate identifier. |
| `USER_DELTA_CACHE_KEY` | Optional Actions secret. Use 32 random bytes encoded in Base64 to store an encrypted user bookmark across runners. |

On a self-hosted runner for a private or internal repository, the workflow can keep the bookmark in the runner account's profile without a key. Each runner builds its own cache and reuses it while the profile persists. For other runners, the workflow uses a full user scan when the encryption key is unset.

Use the workflow's **Measure collection without publishing reports** option for timing tests. Check **Collection timings** in the run summary. The full user scan option bypasses the bookmark once. Application inventories, owners, assignments, permissions, and federation are read fresh in either mode.

The federated credential on the reader's app registration uses issuer `https://token.actions.githubusercontent.com` and audience `api://AzureADTokenExchange`. Its subject must match the reporting repository's `main` branch. The standard subject is `repo:<owner>/<repository>:ref:refs/heads/main`. GitHub repositories with immutable subjects also include the owner and repository IDs. No client secret is needed. [GitHub OIDC reference](https://docs.github.com/en/actions/reference/security/oidc)

Grant the reader these Microsoft Graph **Application permissions** with tenant admin consent.

| Permission | Purpose |
| --- | --- |
| [`Application.Read.All`](https://learn.microsoft.com/en-us/graph/api/application-list?view=graph-rest-1.0) | Required for application and service principal inventory, including owners, assignments, permissions and credential metadata. |
| [`User.Read.All`](https://learn.microsoft.com/en-us/graph/api/user-list?view=graph-rest-1.0) | Required to read employee IDs and mail addresses for owner contact matching. |
| [`RoleManagement.Read.Directory`](https://learn.microsoft.com/en-us/graph/api/rbacapplication-list-roleassignments?view=graph-rest-1.0) | Optional. Adds direct active Entra directory role assignments. Without it, that evidence is shown as unavailable. |

The report uses read permissions only. Email delivery is handled separately.

## Report rules

[config/production.json](config/production.json) controls the report label, checks and exceptions.

| Setting | What it controls |
| --- | --- |
| `tenantDisplayName` | Tenant label shown in the report. |
| `ownerUpnPrefix` | Admin account sign-in prefixes for owner checks and contact matching. Defaults to `["azadmu", "azadma"]`. A single prefix string also works. |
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
