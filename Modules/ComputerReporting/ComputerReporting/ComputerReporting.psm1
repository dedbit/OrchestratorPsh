# ComputerReporting.psm1
# Reports this computer's name, Windows version and last-active time to the Computer Inventory server on a schedule.

# Module-scoped functions don't inherit a caller's $ErrorActionPreference across the module
# boundary (their parent scope is the module, not the caller) - set it here so a real failure
# (a failed copy, icacls, or dot-source) throws instead of being swallowed and silently falling
# through to a false "installed successfully" message.
$ErrorActionPreference = 'Stop'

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

    # /inheritance:r only strips INHERITED ACEs, and /grant:r only replaces the grant for the named
    # trustees - neither removes an unrelated explicit ACE (e.g. a stray DENY, or one left by
    # something else entirely) already sitting on an existing file/folder from before this
    # convention existed. /reset first wipes all explicit ACEs back to inherited-only, and
    # takeown guards against an ownership mismatch blocking even that reset. /T on every step
    # covers existing children too, so a rerun on an already (or partially) populated directory
    # can't leave stale state behind.
    $takeownOutput = & takeown /F $Path /R /D Y 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to take ownership of '$Path' (takeown exit code $LASTEXITCODE): $($takeownOutput -join ' ')"
    }
    $resetOutput = & icacls $Path /reset /T 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to reset the ACL on '$Path' (icacls exit code $LASTEXITCODE): $($resetOutput -join ' ')"
    }
    $grantOutput = & icacls $Path /inheritance:r /grant:r "SYSTEM:(OI)(CI)F" "BUILTIN\Administrators:(OI)(CI)F" /T 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to restrict permissions on '$Path' (icacls exit code $LASTEXITCODE): $($grantOutput -join ' '). Aborting rather than leaving the API key readable by other accounts."
    }

    # Verified by direct reproduction: icacls's /T recursion reliably fixes directories, but does
    # NOT reliably land the grant on every existing file underneath - a file can come out of the
    # /T pass above with zero ACEs (nobody, not even Administrators/SYSTEM, can then read/write/
    # delete it) even though the command reported success. Re-applying the grant directly to each
    # file's own path (rather than via the parent's /T) is what reliably works - confirmed by
    # repeated live testing, not assumed.
    Get-ChildItem -Path $Path -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
        $fileGrantOutput = & icacls $_.FullName /grant:r "SYSTEM:F" "BUILTIN\Administrators:F" 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to restrict permissions on '$($_.FullName)' (icacls exit code $LASTEXITCODE): $($fileGrantOutput -join ' ')."
        }
    }
}

# Antivirus real-time scanning (including plain Windows Defender) can briefly lock a file right
# after a process closes it from writing - a few hundred ms, just long enough for a script running
# statements back-to-back to collide with it, even though the same commands typed by hand (with
# natural pauses between them) sail through. Retries with a short delay ride out that window
# instead of failing the whole install on a transient lock.
function Invoke-ComputerReportingWithRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Action,

        [int]$MaxAttempts = 6,

        [int]$DelayMilliseconds = 500
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            & $Action
            return
        } catch {
            if ($attempt -eq $MaxAttempts) {
                throw
            }
            Start-Sleep -Milliseconds $DelayMilliseconds
        }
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

# Finds the ScheduledTask folder (Run-ComputerReport.bat/.ps1) next to wherever this module was
# imported from. Tries both layouts the module can ship in: sibling of the module file itself
# (a packaged/installed module, where everything sits in one version folder) and sibling of the
# module's parent folder (this repo's dev checkout, where ScheduledTask sits next to the
# ComputerReporting\ subfolder rather than next to ComputerReporting.psm1 itself).
function Get-ComputerReportingSourceScheduledTaskDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ModuleDirectory
    )

    foreach ($candidate in @(
            (Join-Path $ModuleDirectory "ScheduledTask"),
            (Join-Path (Split-Path $ModuleDirectory -Parent) "ScheduledTask")
        )) {
        if (Test-Path (Join-Path $candidate "Run-ComputerReport.bat")) {
            return $candidate
        }
    }

    throw "Could not find the ScheduledTask launcher (Run-ComputerReport.bat) next to the ComputerReporting module at '$ModuleDirectory'."
}

# task-scheduler.ps1 is vendored into this module's own ScheduledTask folder (see that folder's
# copy) specifically so the module is self-contained - packaged/installed on its own, it has no
# CoreUpdaterPackage sibling to fall back to.
function Get-ComputerReportingTaskSchedulerHelperPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScheduledTaskDirectory
    )

    $helperPath = Join-Path $ScheduledTaskDirectory "task-scheduler.ps1"
    if (-not (Test-Path $helperPath)) {
        throw "task-scheduler.ps1 not found at '$helperPath'. It should be vendored alongside Run-ComputerReport.bat/.ps1."
    }
    return $helperPath
}

# Registers the module's scheduled tasks: at startup (10 minute delay) and every 5 minutes thereafter, both running as SYSTEM.
# $WorkingDirectory must already contain task-scheduler.ps1 (Install-ComputerReporting copies it there).
function Register-ComputerReportingScheduledTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BatchFilePath,

        [Parameter(Mandatory = $true)]
        [string]$WorkingDirectory
    )

    $taskSchedulerHelperPath = Join-Path $WorkingDirectory "task-scheduler.ps1"
    if (-not (Test-Path $taskSchedulerHelperPath)) {
        throw "Scheduled task helper not found at $taskSchedulerHelperPath."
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

    $moduleDirectory = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $sourceScheduledTaskDir = Get-ComputerReportingSourceScheduledTaskDirectory -ModuleDirectory $moduleDirectory
    $sourceBatchFilePath = Join-Path $sourceScheduledTaskDir "Run-ComputerReport.bat"
    $sourceRunnerPath = Join-Path $sourceScheduledTaskDir "Run-ComputerReport.ps1"
    $sourceTaskSchedulerHelperPath = Get-ComputerReportingTaskSchedulerHelperPath -ScheduledTaskDirectory $sourceScheduledTaskDir

    $settingsDir = Get-ComputerReportingSettingsDirectory
    $settingsPath = Get-ComputerReportingSettingsPath
    # Runtime files run by the SYSTEM scheduled tasks live under a copy here, not wherever the
    # module happened to be imported from - that source location (a dev checkout, a synced
    # OneDrive folder, ...) is typically writable by the signed-in user, which would otherwise let
    # that user's own unprivileged processes tamper with code that SYSTEM executes every 5 minutes.
    $binDir = Join-Path $settingsDir "bin"
    $destScheduledTaskDir = Join-Path $binDir "ScheduledTask"
    $destModuleDir = Join-Path $binDir "ComputerReporting"
    $destBatchFilePath = Join-Path $destScheduledTaskDir "Run-ComputerReport.bat"
    $normalizedServerUrl = $ServerUrl.TrimEnd('/')

    if ($DryRun) {
        Write-Host "Dry run: would write settings to '$settingsPath' with ServerUrl '$normalizedServerUrl'." -ForegroundColor Cyan
        Write-Host "Dry run: would copy runtime files from '$sourceScheduledTaskDir' to protected folder '$binDir' and register scheduled tasks '$script:StartupTaskName' and '$script:DailyTaskName' under '$script:TaskPath', running '$destBatchFilePath' as SYSTEM." -ForegroundColor Cyan
        return
    }

    if (-not (Test-Path $settingsDir)) {
        New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null
    }
    # Protect the settings directory before writing the key into it, so settings.json inherits an
    # already-locked-down ACL at creation time instead of briefly sitting in a world-readable folder.
    Protect-ComputerReportingSettingsDirectory -Path $settingsDir

    # A settings.json left over from an earlier run (e.g. created under a different ACL/ownership
    # before this module existed, or while the scheduled task was already running and holding it
    # open) can block Set-Content even once the directory's own ACL is correct. Remove it first so
    # the file that gets written is always fresh and inherits the directory's current ACL.
    if (Test-Path -LiteralPath $settingsPath) {
        Invoke-ComputerReportingWithRetry -Action { Remove-Item -LiteralPath $settingsPath -Force -ErrorAction Stop }
    }

    $settings = [PSCustomObject]@{
        ServerUrl = $normalizedServerUrl
        ApiKey    = $ApiKey
    }
    $settingsJson = $settings | ConvertTo-Json
    Invoke-ComputerReportingWithRetry -Action { $settingsJson | Set-Content -Path $settingsPath -Encoding UTF8 -ErrorAction Stop }

    New-Item -ItemType Directory -Path $destScheduledTaskDir, $destModuleDir -Force | Out-Null
    Copy-Item -Path $sourceBatchFilePath -Destination $destScheduledTaskDir -Force
    Copy-Item -Path $sourceRunnerPath -Destination $destScheduledTaskDir -Force
    Copy-Item -Path $sourceTaskSchedulerHelperPath -Destination (Join-Path $destScheduledTaskDir "task-scheduler.ps1") -Force
    Copy-Item -Path (Join-Path $moduleDirectory "ComputerReporting.psd1") -Destination $destModuleDir -Force
    Copy-Item -Path (Join-Path $moduleDirectory "ComputerReporting.psm1") -Destination $destModuleDir -Force
    Protect-ComputerReportingSettingsDirectory -Path $binDir

    Register-ComputerReportingScheduledTask -BatchFilePath $destBatchFilePath -WorkingDirectory $destScheduledTaskDir

    Write-Host "ComputerReporting installed. Settings saved to '$settingsPath'; runtime files protected under '$binDir'; scheduled tasks registered under '$script:TaskPath'." -ForegroundColor Green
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
    $binDir = Join-Path $settingsDir "bin"
    if (Test-Path $binDir) {
        Remove-Item -Path $binDir -Recurse -Force
        Write-Host "Removed runtime files at '$binDir'." -ForegroundColor Green
    }

    if ((Test-Path $settingsDir) -and -not (Get-ChildItem -Path $settingsDir -ErrorAction SilentlyContinue)) {
        Remove-Item -Path $settingsDir -Force
    }

    Write-Host "ComputerReporting uninstalled." -ForegroundColor Green
}

# Export the module functions
Export-ModuleMember -Function Install-ComputerReporting, Send-ComputerReport, Uninstall-ComputerReporting

# Export helpers for testing
Export-ModuleMember -Function Get-ComputerReportingSettingsPath, Get-ComputerReportingSettingsDirectory, Get-ComputerReportingOsInfo
