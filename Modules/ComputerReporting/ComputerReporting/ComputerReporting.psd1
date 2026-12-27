# Module manifest for module 'ComputerReporting'

@{
    # Script module or binary module file associated with this manifest
    RootModule = 'ComputerReporting.psm1'

    # Version number of this module
    ModuleVersion = '0.1.0'

    # ID used to uniquely identify this module
    GUID = '7c2f6a3e-9d4b-4e2a-8b0a-1f6c9d2a5e3b'

    # Author of this module
    Author = 'OrchestratorPsh Team'

    # Company or vendor of this module
    CompanyName = '12C'

    # Copyright statement for this module
    Copyright = '(c) 2026 OrchestratorPsh. All rights reserved.'

    # Description of the functionality provided by this module
    Description = 'Reports this computer''s name, Windows version and last-active time to the Computer Inventory server on a schedule.'

    # Minimum version of the PowerShell engine required by this module
    PowerShellVersion = '5.1'

    # Functions to export from this module
    FunctionsToExport = @('Install-ComputerReporting', 'Send-ComputerReport', 'Uninstall-ComputerReporting', 'Get-ComputerReportingSettingsPath', 'Get-ComputerReportingSettingsDirectory', 'Get-ComputerReportingOsInfo')

    # Cmdlets to export from this module
    CmdletsToExport = @()

    # Variables to export from this module
    VariablesToExport = @()

    # Aliases to export from this module
    AliasesToExport = @()

    # Private data to pass to the module specified in RootModule/ModuleToProcess
    PrivateData = @{
        PSData = @{
            # Tags applied to this module
            Tags = @('ComputerReporting', 'OrchestratorPsh')

            # ReleaseNotes of this module
            ReleaseNotes = 'Initial release.'
        }
    }
}
