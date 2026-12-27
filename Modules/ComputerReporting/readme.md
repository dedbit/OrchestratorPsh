# ComputerReporting Module

Reports this computer's name, Windows version and last-active time to the [Computer Inventory](https://github.com/dedbit/HomeAutomation) server on a schedule.

See the blueprint for the full contract: [dedbit/HomeAutomation specs/blueprint/computer-inventory.md](https://github.com/dedbit/HomeAutomation/blob/main/specs/blueprint/computer-inventory.md). Tracked in [dedbit/OrchestratorPsh#5](https://github.com/dedbit/OrchestratorPsh/issues/5).

## Commands

| Command | Does |
|---|---|
| `Install-ComputerReporting -ServerUrl <url> -ApiKey <key>` | Saves local settings and registers the scheduled tasks. Requires elevation. |
| `Send-ComputerReport` | Sends one check-in using the saved local settings. |
| `Uninstall-ComputerReporting` | Removes the scheduled tasks and local settings. |

```powershell
Import-Module .\ComputerReporting\ComputerReporting.psd1
Install-ComputerReporting -ServerUrl "http://pa18433:8081" -ApiKey "example-key"
Send-ComputerReport
```

## Local settings

`C:\ProgramData\ComputerInventory\settings.json` holds `ServerUrl` and `ApiKey`. The directory's ACL is restricted to `SYSTEM` and `BUILTIN\Administrators` only.

## Scheduled tasks

Two tasks are registered under `\12c\`, both running as `SYSTEM` with "Start when available" on and "Wake the computer" off:

- `ComputerReporting-Startup` — at startup, with a 10 minute delay.
- `ComputerReporting-Daily` — repeats every 5 minutes (name is historical; it is no longer a once-daily trigger).

Both run `ScheduledTask\Run-ComputerReport.bat`, which calls `Send-ComputerReport`.

## API key rotation

Day-to-day operation never calls Key Vault — it only reads the local settings file. Rotation is manual: read/write the canonical key in Azure Key Vault secret `ComputerInventoryApiKey` with this repo's existing `Get-12cKeyVaultSecret`/`Set-12cKeyVaultSecret`, then push the new value out by re-running `Install-ComputerReporting` with the new key on each computer.

## Testing

```powershell
.\test-module.ps1
```

Structural/unit checks only — does not touch `C:\ProgramData`, scheduled tasks, or the real server. Verifying the full check-in against a real server (`Install-ComputerReporting` + `Send-ComputerReport`) is a manual, elevated step.
