# Run-ComputerReport.ps1
# Entry point invoked by the ComputerReporting scheduled tasks. Loads the module and sends one check-in.

$ErrorActionPreference = 'Stop'

try {
    Write-Host "Starting Send-ComputerReport execution..." -ForegroundColor Cyan
    Write-Host "Timestamp: $(Get-Date)" -ForegroundColor Gray

    $scriptRootPath = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $moduleManifestPath = Join-Path (Split-Path $scriptRootPath -Parent) "ComputerReporting\ComputerReporting.psd1"

    if (-not (Test-Path $moduleManifestPath)) {
        throw "ComputerReporting module not found at $moduleManifestPath"
    }

    Import-Module $moduleManifestPath -Force

    Send-ComputerReport

    Write-Host "Send-ComputerReport completed successfully" -ForegroundColor Green
} catch {
    Write-Host "ERROR: Send-ComputerReport failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.Exception.ToString() -ForegroundColor Red
    exit 1
}
