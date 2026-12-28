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
        BIN["C:\ProgramData\ComputerInventory\bin\ (copy of module + launcher + task-scheduler.ps1)"]
        TASKS["Scheduled tasks under \12c\ (SYSTEM)"]
    end

    subgraph "Source (wherever the module was imported from)"
        SRC["ComputerReporting module + ScheduledTask\ (incl. vendored task-scheduler.ps1)"]
    end

    subgraph "Server (dedbit/HomeAutomation)"
        API["POST /api/checkin"]
    end

    ICR --> SETTINGS
    ICR -->|copies from| SRC
    ICR -->|protects, then registers tasks against| BIN
    BIN --> TASKS
    TASKS -->|runs| SCR
    SCR --> SETTINGS
    SCR --> API
    UCR --> SETTINGS
    UCR --> BIN
    UCR --> TASKS
```

## Modules and Components

- **Install-ComputerReporting**: Validates `ServerUrl`/`ApiKey`, writes the local settings file (ACL-restricted to SYSTEM and Administrators), copies the module and `ScheduledTask\` launcher (including the vendored `task-scheduler.ps1`) into `C:\ProgramData\ComputerInventory\bin\`, protects that copy with the same ACL, and registers the two scheduled tasks against the copy — never against wherever the module was originally imported from.
- **Send-ComputerReport**: Reads the local settings file, collects OS info (`Get-CimInstance Win32_OperatingSystem` plus the `DisplayVersion` registry value), and POSTs the check-in.
- **Uninstall-ComputerReporting**: Removes both scheduled tasks, the `bin\` copy, and the local settings file.

## Connections & Accesses

- **Local settings file** – *File System Access*: `C:\ProgramData\ComputerInventory\settings.json`, readable only by SYSTEM and Administrators.
- **Runtime files copy** – *File System Access*: `C:\ProgramData\ComputerInventory\bin\`, readable/writable only by SYSTEM and Administrators — deliberately not wherever the module was imported from, which may be a user-writable location (a dev checkout, a synced folder used by a machine-setup installer, ...).
- **Computer Inventory server** – *HTTPS/HTTP, `X-Api-Key` header*: `POST /api/checkin` on the server configured by `Install-ComputerReporting`.
- **Windows Task Scheduler** – *`task-scheduler.ps1`* (this module's own vendored copy, under `bin\ScheduledTask\`): registers `ComputerReporting-Startup` (at startup, 10 min delay) and `ComputerReporting-Daily` (repeats every 5 minutes; name is historical), both as SYSTEM.

## Data Stores & Configurations

- **`C:\ProgramData\ComputerInventory\settings.json`**: `ServerUrl` and `ApiKey`, written once by `Install-ComputerReporting` and read on every check-in.
- **`C:\ProgramData\ComputerInventory\bin\`**: copy of the module and scheduled-task launcher that the SYSTEM tasks actually run, refreshed on every `Install-ComputerReporting` run.
- **Azure Key Vault secret `ComputerInventoryApiKey`**: canonical key, touched only during manual rotation via this repo's existing `Get-12cKeyVaultSecret`/`Set-12cKeyVaultSecret` — never during day-to-day check-ins.

## Security Considerations

The API key is stored in plain JSON but restricted by filesystem ACL to SYSTEM and Administrators; that directory is locked down before the settings file is written into it, so the key is never briefly readable under the default, more permissive `ProgramData` inheritance. A failed ACL lockdown aborts the install rather than continuing with an unprotected key. The code the SYSTEM tasks execute is likewise copied into an ACL-restricted location rather than run from wherever the module was imported from, so a user-writable import source (e.g. a synced folder) can't be modified after install to run arbitrary code as SYSTEM. Day-to-day operation never contacts Azure or Key Vault, so a compromised scheduled task has no path to the canonical key or any Azure credential.
