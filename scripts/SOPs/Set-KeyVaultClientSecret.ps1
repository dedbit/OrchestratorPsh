<#
.SYNOPSIS
    Creates or rotates a client-secret credential on the OrchestratorPsh app registration, for
    non-interactive Key Vault reads (OAuth2 client_credentials grant, no certificate/JWT).

.DESCRIPTION
    Run this manually, interactively, whenever the client secret needs to be created or rotated
    (e.g. for the InitialSetupPsh ComputerReporting installer, or any other unattended reader that
    uses the client-secret flow instead of the certificate flow). It:
      1. Signs in to Azure if not already signed in with the right tenant/subscription.
      2. Adds a new client-secret credential to the app registration (appId from environments/dev.json).
      3. By default (-KeepExisting $true) leaves any other client-secret credential on the app alone.
         Pass -KeepExisting $false to remove every other one instead, so exactly one is valid
         afterwards (true rotation, not accumulation). The certificate credential used by
         Connect-12AzureWithCertificate is untouched either way.
      4. Writes the new secret (TenantId/ClientId/ClientSecret/ExpiresOn) to the conf file the
         InitialSetupPsh ComputerReporting installer will read it from -
         $env:USERPROFILE\OneDrive\bitrate\Install\InitialSetupPsh\secrets\KeyVaultClientSecret.json.
         That whole OneDrive tree is confirmed not a git repo, so this is safe from accidental commits.

    Meant to be run with no arguments for its normal purpose: recycling the one client secret used
    by the InitialSetupPsh ComputerReporting installer. The parameters exist for the rare case that
    needs something different (a longer/shorter lifetime, or actually revoking old secrets).

    Needs an Azure AD role that can manage this app registration's credentials (e.g. an owner of
    the app registration, or Application Administrator/Cloud Application Administrator in the
    tenant) - the account you sign in with in step 1 must already hold one of these.

    This is an administrative script, not the self-contained installer - Az.Accounts/Az.Resources
    are expected to be installed (or installable from PSGallery) on whatever machine runs this.

.PARAMETER DisplayName
    Label for the new credential, shown in the Entra portal. Default: 'KeyVaultClientSecret'.

.PARAMETER ValidMonths
    How many months until the new secret expires. Default: 12.

.PARAMETER KeepExisting
    Whether to leave other client-secret credentials on the app alone. Default: $true. Pass
    -KeepExisting $false to actually revoke them (true rotation instead of just adding one).

.EXAMPLE
    .\Set-KeyVaultClientSecret.ps1
    Adds a new client secret, valid 12 months, leaving any existing one(s) alone.

.EXAMPLE
    .\Set-KeyVaultClientSecret.ps1 -KeepExisting $false
    Also removes every other client-secret credential on the app, so only the new one is valid.
#>
[CmdletBinding()]
param(
    [string]$DisplayName = 'KeyVaultClientSecret',
    [int]$ValidMonths = 12,
    [bool]$KeepExisting = $true
)

$ErrorActionPreference = 'Stop'

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')

Import-Module (Join-Path $repoRoot 'Modules\OrchestratorAzure\OrchestratorAzure.psd1') -Force
. (Join-Path $repoRoot 'CoreUpdaterPackage\Functions\ConfigurationFunctions.ps1')

Initialize-12Configuration -ConfigFilePathOverride (Join-Path $repoRoot 'environments\dev.json')

if (-not (Get-Module -ListAvailable -Name Az.Resources)) {
    Write-Host "Az.Resources module is not available. Installing..." -ForegroundColor Yellow
    Install-Module -Name Az.Resources -Force -Scope CurrentUser -AllowClobber -Repository PSGallery
}

Write-Host "Signing in (reuses an existing session if already signed in with the right tenant/subscription)..." -ForegroundColor Cyan
$connected = Connect-12Azure
if (-not $connected) {
    throw "Could not sign in to Azure. Re-run this script and complete the sign-in prompt (a device-code link will be printed if no browser is available)."
}

$appId = $global:12cConfig.appId
if ([string]::IsNullOrWhiteSpace($appId)) {
    throw "appId is not set in environments/dev.json."
}

# Get-AzADAppCredential returns both the certificate credential (Type: AsymmetricX509Cert, used by
# Connect-12AzureWithCertificate) and client-secret credentials together - only touch the latter.
$existingCredentials = @(Get-AzADAppCredential -ApplicationId $appId | Where-Object { $_.Type -ne 'AsymmetricX509Cert' })
Write-Host "Found $($existingCredentials.Count) existing client-secret credential(s) on app '$appId' (certificate credential excluded)." -ForegroundColor Yellow

$endDate = (Get-Date).AddMonths($ValidMonths)
Write-Host "Creating new client-secret credential '$DisplayName', valid until $endDate..." -ForegroundColor Cyan
# New-AzADAppCredential has no parameter set combining -ApplicationId with -DisplayName (DisplayName
# there means "look up the app by name", not "label this credential") - use -CustomKeyIdentifier instead.
$newCredential = New-AzADAppCredential -ApplicationId $appId -CustomKeyIdentifier $DisplayName -EndDate $endDate

if (-not $KeepExisting -and $existingCredentials.Count -gt 0) {
    Write-Host "Removing $($existingCredentials.Count) previous client-secret credential(s)..." -ForegroundColor Yellow
    foreach ($credential in $existingCredentials) {
        Remove-AzADAppCredential -ApplicationId $appId -KeyId $credential.KeyId -Confirm:$false
    }
}

$confFilePath = Join-Path $env:USERPROFILE 'OneDrive\bitrate\Install\InitialSetupPsh\secrets\KeyVaultClientSecret.json'
$confDir = Split-Path -Parent $confFilePath
if (-not (Test-Path -LiteralPath $confDir)) {
    New-Item -ItemType Directory -Force -Path $confDir | Out-Null
}

[PSCustomObject]@{
    TenantId     = $global:12cConfig.TenantId
    ClientId     = $appId
    ClientSecret = $newCredential.SecretText
    ExpiresOn    = $endDate
} | ConvertTo-Json | Set-Content -LiteralPath $confFilePath -Encoding UTF8

Write-Host ""
Write-Host "New client secret written to $confFilePath (expires $endDate)." -ForegroundColor Green
Write-Host "Azure will not show this secret value again; the conf file is now the only copy." -ForegroundColor Yellow
