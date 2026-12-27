# ComputerReporting.psm1
# Reports this computer's name, Windows version and last-active time to the Computer Inventory server on a schedule.

$script:TaskPath = "\12c\"
$script:StartupTaskName = "ComputerReporting-Startup"
$script:DailyTaskName = "ComputerReporting-Daily"

function Get-ComputerReportingSettingsDirectory {
    [CmdletBinding()]
    param()
    return (Join-Path $env:ProgramData "ComputerInventory")
}

function Get-ComputerReportingSettingsPath {
    [CmdletBinding()]
    param()
    return (Join-Path (Get-ComputerReportingSettingsDirectory) "settings.json")
}

function Protect-ComputerReportingSettingsDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    # Restrict to SYSTEM and Administrators only, matching the convention this module establishes
    & icacls $Path /inheritance:r /grant:r "SYSTEM:(OI)(CI)F" "BUILTIN\Administrators:(OI)(CI)F" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to restrict permissions on '$Path' (icacls exit code $LASTEXITCODE)."
    }
}

function Assert-ComputerReportingAdministrator {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$SkipAdminCheck
    )

    if ($SkipAdminCheck) {
        return
    }

    $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        throw "This operation requires Administrator privileges. Re-run elevated, or pass -SkipAdminCheck to bypass this check (e.g. for -DryRun)."
    }
}

function Get-ComputerReportingOsInfo {
    [CmdletBinding()]
    param()

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $displayVersion = $null
    try {
        $displayVersion = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).DisplayVersion
    } catch {
        Write-Verbose "Could not read DisplayVersion from the registry: $($_.Exception.Message)"
    }

    return [PSCustomObject]@{
        caption        = $os.Caption
        displayVersion = $displayVersion
        build          = [string]$os.BuildNumber
    }
}

# Registers the module's scheduled tasks: at startup (10 minute delay) and every 5 minutes thereafter, both running as SYSTEM.
function Register-ComputerReportingScheduledTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BatchFilePath,

        [Parameter(Mandatory = $true)]
        [string]$WorkingDirectory
    )

    $scriptRootPath = $PSScriptRoot ? $PSScriptRoot : (Get-Location).Path
    $taskSchedulerHelperPath = Join-Path (Split-Path (Split-Path (Split-Path $scriptRootPath -Parent) -Parent) -Parent) "CoreUpdaterPackage\ScheduledTask\task-scheduler.ps1"

    if (-not (Test-Path $taskSchedulerHelperPath)) {
        throw "Scheduled task helper not found at $taskSchedulerHelperPath. Ensure CoreUpdaterPackage\ScheduledTask\task-scheduler.ps1 exists."
    }
    . $taskSchedulerHelperPath

    CreateOrUpdateSchaduledTask `
        -TaskName $script:StartupTaskName `
        -TaskPath $script:TaskPath `
        -SoftwarePath $BatchFilePath `
        -WorkingDirectory $WorkingDirectory `
        -TriggerKind "AtStartup" `
        -StartupDelay "PT10M" `
        -ServiceAccountUsername "SYSTEM" `
        -StartWhenAvailable

    CreateOrUpdateSchaduledTask `
        -TaskName $script:DailyTaskName `
        -TaskPath $script:TaskPath `
        -SoftwarePath $BatchFilePath `
        -WorkingDirectory $WorkingDirectory `
        -TriggerKind "Repeat" `
        -Interval "PT5M" `
        -ServiceAccountUsername "SYSTEM" `
        -StartWhenAvailable
}

<#
    .SYNOPSIS
    Saves the server URL and API key locally and registers the scheduled tasks that send check-ins.

    .PARAMETER ServerUrl
    Base URL of the Computer Inventory server, e.g. http://pa18433:8081

    .PARAMETER ApiKey
    The shared API key sent as the X-Api-Key header on every check-in.

    .PARAMETER SkipAdminCheck
    Bypasses the Administrator check. Intended for -DryRun or test environments.

    .PARAMETER DryRun
    Reports what would be written/registered without making any changes.

    .EXAMPLE
    Install-ComputerReporting -ServerUrl "http://pa18433:8081" -ApiKey "example-key"
#>
function Install-ComputerReporting {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ServerUrl,

        [Parameter(Mandatory = $true)]
        [string]$ApiKey,

        [Parameter(Mandatory = $false)]
        [switch]$SkipAdminCheck,

        [Parameter(Mandatory = $false)]
        [switch]$DryRun
    )

    Assert-ComputerReportingAdministrator -SkipAdminCheck:$SkipAdminCheck

    if ([string]::IsNullOrWhiteSpace($ApiKey)) {
        throw "ApiKey must not be empty."
    }

    $parsedUrl = $null
    if (-not [System.Uri]::TryCreate($ServerUrl, [System.UriKind]::Absolute, [ref]$parsedUrl) -or $parsedUrl.Scheme -notin @('http', 'https')) {
        throw "ServerUrl must be an absolute http or https URL, e.g. 'http://pa18433:8081'."
    }

    $settingsDir = Get-ComputerReportingSettingsDirectory
    $settingsPath = Get-ComputerReportingSettingsPath
    $scriptRootPath = $PSScriptRoot ? $PSScriptRoot : (Get-Location).Path
    $scheduledTaskDir = Join-Path (Split-Path $scriptRootPath -Parent) "ScheduledTask"
    $batchFilePath = Join-Path $scheduledTaskDir "Run-ComputerReport.bat"
    $normalizedServerUrl = $ServerUrl.TrimEnd('/')

    if ($DryRun) {
        Write-Host "Dry run: would write settings to '$settingsPath' with ServerUrl '$normalizedServerUrl'." -ForegroundColor Cyan
        Write-Host "Dry run: would register scheduled tasks '$script:StartupTaskName' and '$script:DailyTaskName' under '$script:TaskPath', running '$batchFilePath' as SYSTEM." -ForegroundColor Cyan
        return
    }

    if (-not (Test-Path $batchFilePath)) {
        throw "Scheduled task launcher not found at $batchFilePath."
    }

    if (-not (Test-Path $settingsDir)) {
        New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null
    }

    $settings = [PSCustomObject]@{
        ServerUrl = $normalizedServerUrl
        ApiKey    = $ApiKey
    }
    $settings | ConvertTo-Json | Set-Content -Path $settingsPath -Encoding UTF8

    Protect-ComputerReportingSettingsDirectory -Path $settingsDir

    Register-ComputerReportingScheduledTask -BatchFilePath $batchFilePath -WorkingDirectory $scheduledTaskDir

    Write-Host "ComputerReporting installed. Settings saved to '$settingsPath'; scheduled tasks registered under '$script:TaskPath'." -ForegroundColor Green
}

<#
    .SYNOPSIS
    Sends one check-in to the Computer Inventory server using the settings saved by Install-ComputerReporting.

    .EXAMPLE
    Send-ComputerReport
#>
function Send-ComputerReport {
    [CmdletBinding()]
    param()

    $settingsPath = Get-ComputerReportingSettingsPath
    if (-not (Test-Path $settingsPath)) {
        throw "ComputerReporting is not installed (no settings found at '$settingsPath'). Run Install-ComputerReporting first."
    }

    $settings = Get-Content -Path $settingsPath -Raw | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace($settings.ServerUrl) -or [string]::IsNullOrWhiteSpace($settings.ApiKey)) {
        throw "Settings at '$settingsPath' are missing ServerUrl or ApiKey."
    }

    $osInfo = Get-ComputerReportingOsInfo
    $moduleVersion = $MyInvocation.MyCommand.Module.Version.ToString()

    $body = @{
        computerName  = $env:COMPUTERNAME
        os            = @{
            caption        = $osInfo.caption
            displayVersion = $osInfo.displayVersion
            build          = $osInfo.build
        }
        moduleVersion = $moduleVersion
    } | ConvertTo-Json

    $uri = "$($settings.ServerUrl.TrimEnd('/'))/api/checkin"

    try {
        $response = Invoke-RestMethod -Uri $uri -Method Post -Headers @{ "X-Api-Key" = $settings.ApiKey } -ContentType "application/json" -Body $body
        Write-Verbose "Check-in accepted, receivedAt: $($response.receivedAt)"
        return $response
    } catch {
        Write-Error "Failed to send computer report to '$uri': $($_.Exception.Message)"
        throw
    }
}

<#
    .SYNOPSIS
    Removes the ComputerReporting scheduled tasks and local settings from this computer.

    .PARAMETER SkipAdminCheck
    Bypasses the Administrator check.

    .EXAMPLE
    Uninstall-ComputerReporting
#>
function Uninstall-ComputerReporting {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [switch]$SkipAdminCheck
    )

    Assert-ComputerReportingAdministrator -SkipAdminCheck:$SkipAdminCheck

    foreach ($taskName in @($script:StartupTaskName, $script:DailyTaskName)) {
        $existingTask = Get-ScheduledTask -TaskName $taskName -TaskPath $script:TaskPath -ErrorAction SilentlyContinue
        if ($existingTask) {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath $script:TaskPath -Confirm:$false
            Write-Host "Removed scheduled task '$taskName'." -ForegroundColor Green
        } else {
            Write-Verbose "Scheduled task '$taskName' was not registered; nothing to remove."
        }
    }

    $settingsPath = Get-ComputerReportingSettingsPath
    if (Test-Path $settingsPath) {
        Remove-Item -Path $settingsPath -Force
        Write-Host "Removed settings file '$settingsPath'." -ForegroundColor Green
    }

    $settingsDir = Get-ComputerReportingSettingsDirectory
    if ((Test-Path $settingsDir) -and -not (Get-ChildItem -Path $settingsDir -ErrorAction SilentlyContinue)) {
        Remove-Item -Path $settingsDir -Force
    }

    Write-Host "ComputerReporting uninstalled." -ForegroundColor Green
}

# Export the module functions
Export-ModuleMember -Function Install-ComputerReporting, Send-ComputerReport, Uninstall-ComputerReporting

# Export helpers for testing
Export-ModuleMember -Function Get-ComputerReportingSettingsPath, Get-ComputerReportingSettingsDirectory, Get-ComputerReportingOsInfo
