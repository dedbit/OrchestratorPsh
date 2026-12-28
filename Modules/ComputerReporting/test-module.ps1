# test-module.ps1
# Structural/unit tests for the ComputerReporting module.
# Does not touch C:\ProgramData, scheduled tasks, or a real server.

$modulePath = Join-Path ($PSScriptRoot ? $PSScriptRoot : (Get-Location).Path) 'ComputerReporting\ComputerReporting.psd1'
Import-Module -Name $modulePath -Force

$failures = 0

function Assert-True {
    param([string]$Name, [bool]$Condition)
    if ($Condition) {
        Write-Host "PASS: $Name" -ForegroundColor Green
    } else {
        Write-Host "FAIL: $Name" -ForegroundColor Red
        $script:failures++
    }
}

Write-Host "Testing exported commands..." -ForegroundColor Cyan
$exported = (Get-Command -Module ComputerReporting).Name
Assert-True "Install-ComputerReporting is exported" ($exported -contains 'Install-ComputerReporting')
Assert-True "Send-ComputerReport is exported" ($exported -contains 'Send-ComputerReport')
Assert-True "Uninstall-ComputerReporting is exported" ($exported -contains 'Uninstall-ComputerReporting')

Write-Host "Testing settings path helpers..." -ForegroundColor Cyan
$settingsPath = Get-ComputerReportingSettingsPath
Assert-True "Settings path is under ProgramData\ComputerInventory" ($settingsPath -like "*ComputerInventory\settings.json")

Write-Host "Testing Install-ComputerReporting validation..." -ForegroundColor Cyan
try {
    Install-ComputerReporting -ServerUrl "not-a-url" -ApiKey "example-key" -SkipAdminCheck
    Assert-True "Rejects a non-absolute ServerUrl" $false
} catch {
    Assert-True "Rejects a non-absolute ServerUrl" $true
}

try {
    Install-ComputerReporting -ServerUrl "http://example:8081" -ApiKey "" -SkipAdminCheck
    Assert-True "Rejects an empty ApiKey" $false
} catch {
    Assert-True "Rejects an empty ApiKey" $true
}

Write-Host "Testing Install-ComputerReporting -DryRun makes no changes..." -ForegroundColor Cyan
$settingsExistedBefore = Test-Path $settingsPath
try {
    Install-ComputerReporting -ServerUrl "http://example:8081" -ApiKey "example-key" -SkipAdminCheck -DryRun
    $settingsExistsAfter = Test-Path $settingsPath
    Assert-True "DryRun does not create the settings file" ($settingsExistedBefore -eq $settingsExistsAfter)
} catch {
    Write-Host "FAIL: Install-ComputerReporting -DryRun threw: $($_.Exception.Message)" -ForegroundColor Red
    $failures++
}

Write-Host "Testing Send-ComputerReport without installed settings..." -ForegroundColor Cyan
if (-not (Test-Path $settingsPath)) {
    try {
        Send-ComputerReport
        Assert-True "Throws when not installed" $false
    } catch {
        Assert-True "Throws when not installed" $true
    }
} else {
    Write-Host "SKIP: settings file already exists on this machine; skipping not-installed check." -ForegroundColor Yellow
}

Write-Host "Testing Get-ComputerReportingOsInfo..." -ForegroundColor Cyan
try {
    $osInfo = Get-ComputerReportingOsInfo
    Assert-True "os.caption is populated" (-not [string]::IsNullOrWhiteSpace($osInfo.caption))
    Assert-True "os.build is populated" (-not [string]::IsNullOrWhiteSpace($osInfo.build))
} catch {
    Write-Host "FAIL: Get-ComputerReportingOsInfo threw: $($_.Exception.Message)" -ForegroundColor Red
    $failures++
}

if ($failures -gt 0) {
    Write-Error "$failures test(s) failed."
    exit 1
}

Write-Host "All ComputerReporting module tests passed." -ForegroundColor Green
