# ComputerReporting Module Architecture

## Project Overview
Reports this computer's name, Windows version and last-active time to the Computer Inventory server (`dedbit/HomeAutomation`) on a schedule, via two scheduled tasks that both call `Send-ComputerReport`.

## System Architecture

```mermaid
graph TD
    subgraph "ComputerReporting Module"
        ICR[Install-ComputerReporting]
        SCR[Send-ComputerReport]
        UCR[Uninstall-ComputerReporting]
    end

    subgraph "Local Machine"
        SETTINGS["C:\ProgramData\ComputerInventory\settings.json"]
        TASKS["Scheduled tasks under \12c\ (SYSTEM)"]
    end

    subgraph "Shared Helper"
        TS[CoreUpdaterPackage/ScheduledTask/task-scheduler.ps1]
    end

    subgraph "Server (dedbit/HomeAutomation)"
        API["POST /api/checkin"]
    end

    ICR --> SETTINGS
    ICR --> TS
    TS --> TASKS
    TASKS -->|runs| SCR
    SCR --> SETTINGS
    SCR --> API
    UCR --> SETTINGS
    UCR --> TASKS
```

## Modules and Components

- **Install-ComputerReporting**: Validates `ServerUrl`/`ApiKey`, writes the local settings file (ACL-restricted to SYSTEM and Administrators), and registers the two scheduled tasks via the shared `task-scheduler.ps1` helper.
- **Send-ComputerReport**: Reads the local settings file, collects OS info (`Get-CimInstance Win32_OperatingSystem` plus the `DisplayVersion` registry value), and POSTs the check-in.
- **Uninstall-ComputerReporting**: Removes both scheduled tasks and the local settings file.

## Connections & Accesses

- **Local settings file** – *File System Access*: `C:\ProgramData\ComputerInventory\settings.json`, readable only by SYSTEM and Administrators.
- **Computer Inventory server** – *HTTPS/HTTP, `X-Api-Key` header*: `POST /api/checkin` on the server configured by `Install-ComputerReporting`.
- **Windows Task Scheduler** – *`task-scheduler.ps1`*: registers `ComputerReporting-Startup` (at startup, 10 min delay) and `ComputerReporting-Daily` (repeats every 5 minutes; name is historical), both as SYSTEM.

## Data Stores & Configurations

- **`C:\ProgramData\ComputerInventory\settings.json`**: `ServerUrl` and `ApiKey`, written once by `Install-ComputerReporting` and read on every check-in.
- **Azure Key Vault secret `ComputerInventoryApiKey`**: canonical key, touched only during manual rotation via this repo's existing `Get-12cKeyVaultSecret`/`Set-12cKeyVaultSecret` — never during day-to-day check-ins.

## Security Considerations

The API key is stored in plain JSON but restricted by filesystem ACL to SYSTEM and Administrators. Day-to-day operation never contacts Azure or Key Vault, so a compromised scheduled task has no path to the canonical key or any Azure credential.
