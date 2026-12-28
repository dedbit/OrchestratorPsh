# OrchestratorPsh Blueprint

The application as it is now. See [Blueprint.md](../../../../.copilot/ArtifactTemplates/Blueprint.md) for how this file is maintained.

OrchestratorPsh is a PowerShell module suite that runs item-processing workflows as a state machine persisted in Azure Cosmos DB, and a separate self-updating mechanism that keeps those PowerShell modules current on each machine from a private NuGet feed. There is no web front end; every interface is a PowerShell function, script, or scheduled task.

## Infrastructure

| Component | Type | Role |
|---|---|---|
| `Modules/Configuration` | PS module | Loads `environments/*.json` into `$Global:12cConfig`. |
| `Modules/CommonConnections` | PS module | Reads `Connections` (non-Azure, e.g. SQL Server) from the same JSON, independently cached. |
| `Modules/Packaging` | PS module | Builds/publishes NuGet packages for all modules; also supplies `Ensure-NuGetProvider` used by OrchestratorAzure. |
| `Modules/OrchestratorAzure` | PS module | Azure sign-in (interactive or certificate) and Key Vault secret get/set. Depends on Packaging. |
| `Modules/OrchestratorCommon` | PS module | Thin backward-compatibility wrapper that re-exports OrchestratorAzure's functions under the old module name. |
| `Modules/CosmosDB` (`CosmosDBPackage`) | PS module | Cosmos DB item/query operations over the SQL REST API, authenticating with a connection string pulled from Key Vault via `$Global:12cConfig`. |
| `Modules/OrchestratorRouting` | PS module | State machine: evaluates a routing schema against an item's `State`/`Progress`/`RetryCount` and persists transitions via CosmosDB. |
| `Modules/Worker` | PS module | Batch-processes RoutingItems stage by stage, calling user-supplied stage functions and updating `Progress` only. |
| `Modules/MessagingModule` | PS module | Placeholder (`Send-Message`/`Receive-Message` are stubs, no real transport yet). |
| `Modules/ComputerReporting` | PS module | Reports this computer's name, Windows version and last-active time to the `HomeAutomation` repo's Computer Inventory server. Standalone; reuses `CoreUpdaterPackage/ScheduledTask/task-scheduler.ps1` for scheduled-task registration. |
| `CoreUpdaterPackage` | Script package | Self-contained updater: reads a package list, checks the Azure DevOps Artifacts feed, installs/upgrades local modules. Ships its own copies of the Configuration/OrchestratorAzure/Packaging functions (`Functions/*.ps1`) so it has no module dependency at update time. |
| `CoreUpdaterPackage/ScheduledTask` | Scripts | Installs a Windows Task Scheduler job (`\12c\Update-12cModules-Task`) that runs the updater, by default daily at 03:00, as SYSTEM. |
| `Modules/Worker/ScheduledTask` | Scripts | Installs a separate scheduled task that runs `Invoke-Worker`. |
| `Infrastructure/*.bicep` | IaC | Deploys the Azure resources below. |

Connections between components:

```mermaid
graph TD
    Worker --> OrchestratorRouting
    OrchestratorRouting --> CosmosDBPackage
    OrchestratorCommon --> OrchestratorAzure
    OrchestratorAzure --> Packaging
    CosmosDBPackage --> Configuration
    CoreUpdaterPackage -->|own copies| OrchestratorAzureFn[Azure+Packaging functions]
    CoreUpdaterPackage --> ArtifactsFeed[Azure DevOps Artifacts]
    CoreUpdaterPackage --> KeyVault[Azure Key Vault]
    CosmosDBPackage --> KeyVault
    OrchestratorAzure --> KeyVault
```

Azure resources (`Infrastructure/main.bicep` and its modules):
- **Resource group** — one per environment, tagged with the GitHub repo URL.
- **Key Vault** (`keyVault.bicep`) — standard SKU, tenant-scoped. Access policies grant an "owner" object full secret rights and the app's service principal `get`/`list` on secrets. Network ACLs default-deny with a fixed office/VPN IP allow-list.
- **Cosmos DB account** (`cosmosDb.bicep`) — serverless, session consistency, single region, periodic backup (4h interval / 8h retention). Contains SQL database `OrchestratorDb` and container `Items`, partitioned on `/partitionKey`.
- **Storage account** (`storageAccount.bicep`) — `StorageV2`, `Standard_LRS`, HTTPS-only, currently tagged `purpose: test` (not yet consumed by any module).

## Interfaces

Everything is a PowerShell function (exported from a module) or a script. One example per function family; see the module's `.psm1`/`.ps1` for the full parameter set.

### Configuration & connections
- `Initialize-12Configuration [-ConfigFilePathOverride <path>]` — loads `environments/dev.json` (default) into `$Global:12cConfig`.
  ```powershell
  Initialize-12Configuration
  $Global:12cConfig.keyVaultName
  ```
- `Get-12cConnection [-ConnectionName <string>] [-ConfigFilePathOverride <path>]` — returns the `Connections.Default` entry, or a named nested property, from the same JSON (separate cache from `Initialize-12Configuration`).
  ```powershell
  Get-12cConnection -ConnectionName "Connections.Default"
  ```

### Azure & Key Vault
- `Connect-12Azure [-ForceNewLogin] [-SkipSubscriptionCheck]` — interactive sign-in using tenant/subscription from `$Global:12cConfig`.
- `Connect-12AzureWithCertificate` — unattended sign-in as the app's service principal using `certThumbprint`/`appId`/`tenantId` from config.
- `Get-12cKeyVaultSecret -SecretName <string>` / `Set-12cKeyVaultSecret -SecretName <string> -SecretValue <string>`.
  ```powershell
  Connect-12AzureWithCertificate
  $pat = Get-12cKeyVaultSecret -SecretName "PAT"
  ```
- `Get-ServicePrincipalObjectId -AppId <string> -TenantId <string> -SubscriptionId <string>`.

### Cosmos DB (low-level item store)
- `Get-12cItem -Id <string> [-PartitionKey <string>] [-DatabaseName "12cOrchestrator"] [-ContainerName "Items"]`
- `Set-12cItem -Item <object> [-DatabaseName] [-ContainerName]` — upserts; adds `partitionKey` = `id` if missing.
- `Remove-12cItem -Id <string> [-PartitionKey] [-DatabaseName] [-ContainerName]`
- `Invoke-12cCosmosDbSqlQuery -SqlQuery <string> [-Parameters <hashtable>] [-DatabaseName] [-ContainerName]`
  ```powershell
  Invoke-12cCosmosDbSqlQuery -SqlQuery "SELECT * FROM c WHERE c.State = @state" -Parameters @{ state = "stage1" } -DatabaseName "OrchestratorDb" -ContainerName "Items"
  ```
  Note: this module's own defaults (`DatabaseName`/`ContainerName` = `12cOrchestrator`/`Items`) differ from what OrchestratorRouting always passes (`OrchestratorDb`/`Items`); the routing layer's values are the ones actually used in practice.

### Routing (state machine, one level above Cosmos DB)
- `New-RoutingItem -ItemId <string> -State <string> [-Progress "ready"] [-RetryCount 0]`
- `Get-RoutingItem -ItemId <string>` / `Get-RoutingItemsByState -State <string> [-Progress <string>]` / `Get-RoutingItemsAll [-Top 100]`
- `Invoke-RoutingBySchema -Item <object> -RoutingSchema <object>` — the routing engine; see Scenarios below.
- `Move-State -ItemId <string> -State <string>` / `Update-ItemProgress -Item <object> -Progress <string|ProgressState>`
  ```powershell
  $item = New-RoutingItem -ItemId "order-123" -State "stage1"
  $schema = Get-Content .\Modules\OrchestratorRouting\sample-routing-schema.json -Raw | ConvertFrom-Json
  Invoke-RoutingBySchema -Item $item -RoutingSchema $schema
  ```

### Worker (batch driver over Routing)
- `Invoke-Worker [-Stages <string[]>]` — defaults to `@("initialize","setreadonly","upload")` if `-Stages` is omitted.
  ```powershell
  Invoke-Worker -Stages @("Initialize", "SetReadOnly", "Upload")
  ```
- `Invoke-StageProcessor -Stage <string> -StageFunctionMap <hashtable>` / `Invoke-ItemProcessor -Item <object> -StageFunction <string|scriptblock> -Stage <string>` — lower-level pieces `Invoke-Worker` composes.
- `Get-StageFunctionMap` / `Get-DefaultStages` — override these (or pass `-Stages`) to change what runs; a stage function receives the RoutingItem as its first argument, e.g. `"Upload" = { param($item) Invoke-Upload -Item $item -Timeout 300 }`.

### Packaging (build/publish NuGet packages)
- `.\build.ps1` / `.\publish.ps1` per module — wraps `Invoke-NuGetPack`, `Set-PackageVersionIncrement`, `Publish-NuGetPackageAndCleanup`, `Ensure-NuGetFeedConfigured`.
  ```powershell
  cd Modules/CosmosDB; .\build.ps1; .\publish.ps1
  ```

### Updater (keeps installed modules current)
- `CoreUpdaterPackage\Update-12cModules.ps1` — no parameters; reads the package list from Key Vault secret `Packages` (falls back to local `packages.json`), connects with a certificate, and installs/upgrades each package from the Artifacts feed. Must run elevated (uses `-Scope AllUsers`).
  ```powershell
  cd CoreUpdaterPackage; .\Update-12cModules.ps1
  ```
- `CoreUpdaterPackage\ScheduledTask\Install-ScheduledTask.ps1 [-TaskName] [-TriggerType] [-TriggerTime]` — registers the above as a scheduled task.

### Computer reporting (checks in with the Computer Inventory server)
- `Install-ComputerReporting -ServerUrl <url> -ApiKey <key> [-SkipAdminCheck] [-DryRun]` — saves local settings and registers two scheduled tasks (at startup, then repeating every 5 minutes). Requires elevation.
- `Send-ComputerReport` — sends one check-in using the saved local settings.
- `Uninstall-ComputerReporting [-SkipAdminCheck]` — removes the scheduled tasks and local settings.
  ```powershell
  Install-ComputerReporting -ServerUrl "http://pa18433:8081" -ApiKey "example-key"
  Send-ComputerReport
  ```

## Data models

### RoutingItem (Cosmos DB `OrchestratorDb.Items` document)

| Property | Type | Notes |
|---|---|---|
| `id` | string | Document id; also the default partition key. |
| `partitionKey` | string | Defaults to `id` if not set explicitly. |
| `ItemId` | string | Legacy alias for `id`, kept in sync by `Assert-ItemStructure`. |
| `State` | string | Current routing stage name, stored lower-case. |
| `Progress` | string | One of `ready`, `inprogress`, `completed`, `validationerror`, `failed`, `hold` (backed by the `ProgressState` enum; `Ready`=0 .. `Hold`=5). |
| `RetryCount` | int | Defaults to 0; incremented by `Invoke-RoutingBySchema` on retryable failures. |

```json
{
  "id": "order-00042",
  "partitionKey": "order-00042",
  "ItemId": "order-00042",
  "State": "stage1",
  "Progress": "ready",
  "RetryCount": 0
}
```

### Routing schema (JSON, one entry per state)

| Property | Type | Notes |
|---|---|---|
| `DefaultNextStage` | string | Required. State to move to when `Progress` is `completed`. |
| `DefaultFailStage` | string | Optional. State to move to once retries are exhausted on `failed`. If absent, the item stays in its current state with `Progress = failed`. |
| `Retry` | int | Optional, default 0. Max retries before `DefaultFailStage` applies. |

```json
{
  "stage1": { "DefaultNextStage": "stage2", "DefaultFailStage": "failed_stage", "Retry": 3 },
  "failed_stage": { "DefaultNextStage": "manual_review" }
}
```

### Connection configuration (`environments/*.json`)

| Property | Type | Notes |
|---|---|---|
| `tenantId`, `subscriptionId` | string (GUID) | Azure AD tenant / subscription. |
| `keyVaultName`, `resourceGroupName`, `storageAccountName`, `cosmosDbAccountName` | string | Resource names, also used as Bicep parameters. |
| `location` | string | Azure region, e.g. `West Europe`. |
| `appName`, `appId`, `appObjectId` | string | App registration used for certificate auth. |
| `certName`, `certThumbprint`, `expiryYears` | string/int | Certificate used by `Connect-12AzureWithCertificate`. |
| `artifactsFeedUrl`, `artifactsFeedUrlV2` | string (URL) | Azure DevOps Artifacts NuGet v3/v2 feed endpoints. |
| `Connections` | object | Non-Azure connections, keyed by name (e.g. `Default`), consumed by `Get-12cConnection`. |

```json
{
  "tenantId": "00000000-0000-0000-0000-000000000001",
  "subscriptionId": "00000000-0000-0000-0000-000000000002",
  "keyVaultName": "example-dev-kv",
  "resourceGroupName": "example-dev-rg",
  "storageAccountName": "examplestorage",
  "cosmosDbAccountName": "example-dev-cosmos",
  "location": "West Europe",
  "appName": "OrchestratorPsh",
  "appId": "00000000-0000-0000-0000-000000000003",
  "appObjectId": "00000000-0000-0000-0000-000000000004",
  "certName": "ExampleKv",
  "certThumbprint": "0000000000000000000000000000000000000a",
  "expiryYears": 1,
  "artifactsFeedUrl": "https://pkgs.dev.azure.com/example-org/example-project/_packaging/OrchestratorPsh/nuget/v3/index.json",
  "Connections": { "Default": { "Name": "Default", "Type": "SqlServer", "Host": "localhost", "UserName": "sa", "Password": "example" } }
}
```

## Validations and error responses

These are functions, not endpoints — "error response" means what the function throws or writes.

- `Assert-ItemStructure` (OrchestratorRouting): throws `"Item must have an 'id' or 'ItemId' property"` if both are missing; throws if `State` or `Progress` is missing; adds `RetryCount = 0` silently if absent; backfills whichever of `id`/`ItemId` is missing from the other.
- `ConvertTo-ProgressState`: throws `"Invalid progress value: '<value>'. Valid values are: ready, inprogress, completed, validationerror, failed, hold"` for any value not matching the enum (case-insensitive).
- `Invoke-RoutingBySchema`: throws `"No routing configuration found for state '<state>'"` if the schema has no matching key; throws `"DefaultNextStage is required for state '<state>'"` if that state's config omits it.
- `Set-12cItem` / Cosmos item functions: throw `"Item must have an 'id' property"` before calling the REST API; all REST failures are rethrown after a `Write-Error` with the underlying exception message (connection string, keys, etc. are never included in the message).
- `Initialize-12Configuration` / `Get-12cCosmosConnection`: throw if the config file is missing, or if `$Global:12cConfig` was never initialized — callers must call `Initialize-12Configuration` first.
- `Get-12cKeyVaultSecret`: throws if `keyVaultName` is blank in config, or if the secret value can't be extracted from the `Az` response shape.
- Worker (`Invoke-ItemProcessor`): catches any exception from the stage function, sets `Progress = Failed`, writes the error to the console, and continues — a single item's failure never stops the batch. `Invoke-StageProcessor` warns and skips a stage if no function is mapped, or if a mapped function name isn't loaded.

## Authentication and permissions

There is no end-user auth layer; "who can call what" is "who can run PowerShell with which Azure identity."

| Identity | Used by | Grants |
|---|---|---|
| Interactive user (`Connect-12Azure`) | Manual development/ops work | Whatever RBAC/Key Vault access policy the signed-in user already has. |
| App registration + certificate (`Connect-12AzureWithCertificate`) | `CoreUpdaterPackage`, scheduled tasks, any unattended run | Key Vault access policy: `get`, `list` on secrets only (see `keyVault.bicep`). Cannot create/delete secrets. |
| "Owner" object (`ownerObjectId` Key Vault access policy) | Whoever deploys/administers the vault | Full secret rights: `get, list, set, delete, recover, backup, restore`. |
| Cosmos DB account key (via connection string in Key Vault) | Any module calling the CosmosDB package | Full read/write on the `OrchestratorDb` database — there is no per-container or read-only key in use. |

## External integrations

| System | Why |
|---|---|
| Azure Key Vault | Single source of secrets: Cosmos DB connection string, PAT for Artifacts feed, package list, certificate. |
| Azure DevOps Artifacts (NuGet feed `OrchestratorPshRepo22`) | Distribution point for all OrchestratorPsh PowerShell modules; `CoreUpdaterPackage` installs from it, `Packaging` publishes to it. |
| Azure Cosmos DB (SQL API, REST, no SDK) | Persistent store for RoutingItem state; all calls are hand-rolled HMAC-SHA256-signed REST requests, not the Cosmos SDK. |
| Azure AD (app registration + service principal) | Identity used for unattended/certificate-based access to the above. |
| Windows Task Scheduler | Runs the updater, the worker, and computer reporting unattended on each machine. |
| `HomeAutomation`'s Computer Inventory server (`POST /api/checkin`) | Receives this computer's name/OS/module version check-ins from `Modules/ComputerReporting`. Implemented in the separate `dedbit/HomeAutomation` repo; see its blueprint for the server-side contract. |

## Environments

| | Dev | Local |
|---|---|---|
| Purpose | Only environment defined today (`environments/dev.json`); also doubles as "prod" until a separate file exists. | Developer workstation running the same scripts against the Dev Azure resources — there is no separate local-only backend. |
| Resource group | `<appName>-dev-rg` | n/a |
| Key Vault | `<appName>-dev-kv` | same (reached over the network, subject to the vault's IP allow-list) |
| Cosmos DB account | `<appName>-dev-cosmos`, database `OrchestratorDb`, container `Items` | same |
| Storage account | `<appName>storage` | same (not yet consumed by any module) |
| Identity | Interactive Azure AD sign-in (`Connect-12Azure`) or the app's certificate (`Connect-12AzureWithCertificate`) | same two options |
| Secrets | Key Vault: `CosmosDbConnectionString`, `PAT`, `Packages` | Resolved the same way — there is no `.env`/local secret file; `Initialize-12Configuration` only loads non-secret config from `environments/dev.json`. |
| How to start | Import the module(s) needed, run `Initialize-12Configuration`, then `Connect-12Azure` or `Connect-12AzureWithCertificate`. | Same steps, from a PowerShell 5.1+/7 prompt in the repo. |
| What differs from deployed | Nothing structural — the scheduled-task automation (Update-12cModules, Worker) is what normally stands in for "deployed"; a developer just runs the same scripts manually. | |

## Access

| What | For | How to get it | Local use | End-to-end test | Sandbox |
|---|---|---|---|---|---|
| Azure AD sign-in (interactive) | Any manual Azure/Key Vault/Cosmos DB operation | Be added to the Dev subscription/tenant; request Key Vault access policy from the vault owner. | `Connect-12Azure` prompts for sign-in. | Run any module's `test-integration.ps1` after signing in. | None — Dev is the only environment; use test data (e.g. `test-` prefixed item ids) and clean up afterwards. |
| App certificate (`OrchestratorPshKv`) | Unattended scripts (updater, worker, scheduled tasks) | Provisioned via `Installation/Certificate/1-CreateCertificate.ps1` + `2-AzureConfiguration.ps1`; installed into the current user's personal certificate store. | `Connect-12AzureWithCertificate` reads the thumbprint from `environments/dev.json`. | Same test scripts, run as the service principal. | None. |
| Azure DevOps PAT | Installing/publishing NuGet packages against the Artifacts feed | Stored as Key Vault secret `PAT`; request from whoever administers the Azure DevOps project. | `Get-12cKeyVaultSecret -SecretName "PAT"` after Azure sign-in. | `CoreUpdaterPackage\test-artifacts-feed.ps1`. | None. |
| Key Vault network access | Any Key Vault call from outside Azure services | Your public IP must be on the allow-list in `Infrastructure/keyVault.bicep`; ask the vault owner to add it and redeploy. | N/A once allow-listed. | N/A | None. |
| Computer Inventory API key | Authenticating `Send-ComputerReport` check-ins (day-to-day) | Any value agreed with the server's `.env`; canonical value lives in Key Vault secret `ComputerInventoryApiKey`, rotated manually via `Get-12cKeyVaultSecret`/`Set-12cKeyVaultSecret`. | `Install-ComputerReporting -ServerUrl <url> -ApiKey <key>` saves it locally; day-to-day runs never touch Key Vault. | `POST /api/checkin` against a local or test server instance with a test key. | None — use a disposable test key against a local `HomeAutomation` instance, not the real server. |

Agents should use the app certificate identity (least-privileged: secrets `get`/`list` only) for any automated end-to-end test, never the owner identity.

## Configuration stores

| Store | Holds | Environments | How to change |
|---|---|---|---|
| `environments/dev.json` | Tenant/subscription ids, resource names, app/cert identifiers, Artifacts feed URLs, non-Azure `Connections` | Dev (only file present today) | Edit directly and redeploy `Infrastructure/main.bicep` if a resource name changed; committed, not gitignored — contains only resource identifiers and a certificate thumbprint, not secret values. |
| Azure Key Vault (`<appName>-dev-kv`) | `CosmosDbConnectionString`, `PAT`, `Packages` (JSON array of module names) secrets | Dev | `Set-12cKeyVaultSecret -SecretName <name> -SecretValue <value>` using the owner identity, or via Azure Portal/CLI. |
| `CoreUpdaterPackage/config.json` / `packages.json` | Standalone copy of the tenant/app/cert ids and the fallback package list, used only by the updater when it can't reach Key Vault | Dev | Edit directly; kept in sync with `environments/dev.json` by hand. |
| `Modules/OrchestratorRouting/sample-routing-schema.json` | Example routing schema for tests/demos | n/a | Edit directly; real schemas are passed in-memory to `Invoke-RoutingBySchema` by the caller, not loaded from a fixed path. |
| `C:\ProgramData\ComputerInventory\settings.json` on each computer running `Modules/ComputerReporting` | `ServerUrl`, `ApiKey` for that computer's check-ins; ACL-restricted to SYSTEM and Administrators | Dev/prod home-network server | Set via `Install-ComputerReporting`; during key rotation, re-run it with the new key from Key Vault. |

There is no local-only `.env`-style file in this repo: local runs read the same `environments/dev.json` as everything else. (`Modules/ComputerReporting`'s per-computer settings file is a separate, machine-local store it introduces — see above.)

## Scenarios

```gherkin
Feature: Routing an item through its workflow stages

  Scenario: Item completes a stage and advances
    Given a RoutingItem "order-1" in state "stage1" with progress "completed"
    And a routing schema where "stage1" has DefaultNextStage "stage2"
    When the item is routed against the schema
    Then the item's state becomes "stage2"
    And the item's progress becomes "ready"

  Scenario: Item fails but has retries left
    Given a RoutingItem "order-2" in state "stage1" with progress "failed" and RetryCount 0
    And a routing schema where "stage1" allows up to 3 retries
    When the item is routed against the schema
    Then the item's state stays "stage1"
    And the item's progress becomes "ready"
    And the item's RetryCount becomes 1

  Scenario: Item exhausts its retries and moves to the fail stage
    Given a RoutingItem "order-3" in state "stage1" with progress "failed" and RetryCount 3
    And a routing schema where "stage1" allows up to 3 retries and DefaultFailStage "failed_stage"
    When the item is routed against the schema
    Then the item's state becomes "failed_stage"
    And the item's progress becomes "ready"

Feature: Worker batch processing

  Scenario: A stage with ready items processes successfully
    Given RoutingItems in state "Initialize" with progress "ready"
    And a stage function "Invoke-Initialize" mapped to stage "Initialize"
    When the worker runs for stage "Initialize"
    Then each item's progress becomes "inprogress" and then "completed"

  Scenario: A stage function throws for one item
    Given two RoutingItems in state "Upload" with progress "ready"
    And the mapped stage function throws for the first item only
    When the worker runs for stage "Upload"
    Then the first item's progress becomes "failed"
    And the second item's progress still becomes "completed"

Feature: Keeping local modules up to date

  Scenario: A newer package version exists in the Artifacts feed
    Given the updater is running as an elevated, certificate-authenticated session
    And a locally installed module is older than the version in the feed
    When Update-12cModules.ps1 runs
    Then the older module is uninstalled and the latest version is installed

  Scenario: Key Vault is unreachable
    Given the updater cannot retrieve the "Packages" secret from Key Vault
    When Update-12cModules.ps1 runs
    Then it falls back to the local packages.json file
    And processing continues for every package in that file

Feature: Reporting this computer to the Computer Inventory server

  Scenario: First check-in after install
    Given Install-ComputerReporting has saved a ServerUrl and ApiKey
    When Send-ComputerReport runs
    Then it POSTs computerName, os info and moduleVersion to <ServerUrl>/api/checkin with header X-Api-Key
    And it returns the server's receivedAt timestamp

  Scenario: The module is not installed yet
    Given no settings file exists at C:\ProgramData\ComputerInventory\settings.json
    When Send-ComputerReport runs
    Then it throws instead of sending a request
```
