# Deploy AFD + ACA (Custom VNET + Private Endpoint)
# Usage: .\deploy.ps1 [-ResourceGroup <name>] [-Location <location>]

param(
    [string]$ResourceGroup = "afd-aca-vnet-1",
    [string]$Location = "swedencentral"
)

$ErrorActionPreference = "Stop"

Write-Host "=== AFD + ACA (Custom VNET + Private Endpoint) Deployment ===" -ForegroundColor Cyan
Write-Host "Resource Group: $ResourceGroup"
Write-Host "Location:       $Location"
Write-Host ""

# Ensure Microsoft.Cdn provider is registered
Write-Host "[1/5] Registering Microsoft.Cdn resource provider..." -ForegroundColor Yellow
az provider register --namespace Microsoft.Cdn 2>$null

# Create resource group
Write-Host "[2/5] Creating resource group..." -ForegroundColor Yellow
az group create --name $ResourceGroup --location $Location --output none

# Deploy bicep template
Write-Host "[3/5] Deploying Bicep template (this takes ~10-15 minutes)..." -ForegroundColor Yellow
$deployJson = az deployment group create `
    --resource-group $ResourceGroup `
    --template-file main.bicep `
    --parameters location=$Location `
    --output json 2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host "Deployment FAILED:" -ForegroundColor Red
    Write-Host $deployJson
    exit 1
}

$deploy = $deployJson | ConvertFrom-Json
$afdHostname = $deploy.properties.outputs.afdEndpointHostname.value
$acaFqdn = $deploy.properties.outputs.containerAppFqdn.value
$envName = $deploy.properties.outputs.environmentName.value
$vnetName = $deploy.properties.outputs.vnetName.value
$dnsZoneName = $deploy.properties.outputs.privateDnsZoneName.value

Write-Host "  Bicep deployment succeeded." -ForegroundColor Green

# Create DNS A record (post-deployment — needs runtime values)
Write-Host "[4/5] Configuring private DNS A record..." -ForegroundColor Yellow

$envDefaultDomain = az containerapp env show `
    --name $envName --resource-group $ResourceGroup `
    --query "properties.defaultDomain" -o tsv

# Extract the subdomain (first segment before the first dot)
$dnsRecordName = ($envDefaultDomain -split '\.')[0]

$peIp = az network private-endpoint list `
    --resource-group $ResourceGroup `
    --query "[0].customDnsConfigs[0].ipAddresses[0]" -o tsv

Write-Host "  DNS Record: $dnsRecordName -> $peIp"
az network private-dns record-set a add-record `
    --resource-group $ResourceGroup `
    --zone-name $dnsZoneName `
    --record-set-name $dnsRecordName `
    --ipv4-address $peIp --output none 2>$null

# Approve all pending PE connections
Write-Host "[5/5] Approving private endpoint connections..." -ForegroundColor Yellow

$peConnections = az network private-endpoint-connection list `
    --name $envName --resource-group $ResourceGroup `
    --type Microsoft.App/managedEnvironments --output json | ConvertFrom-Json

$pending = $peConnections | Where-Object { $_.properties.privateLinkServiceConnectionState.status -eq "Pending" }
foreach ($conn in $pending) {
    Write-Host "  Approving: $($conn.name)"
    az network private-endpoint-connection approve --id $conn.id --output none
}

if ($pending.Count -eq 0) {
    Write-Host "  All connections already approved." -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "=== Deployment Complete ===" -ForegroundColor Green
Write-Host "AFD Endpoint:    https://$afdHostname"
Write-Host "ACA FQDN:        $acaFqdn"
Write-Host "PE Private IP:   $peIp"
Write-Host "DNS Record:      $dnsRecordName.$dnsZoneName -> $peIp"
Write-Host ""
Write-Host "NOTE: AFD global propagation can take 5-10 minutes." -ForegroundColor Yellow
Write-Host "Run .\test.ps1 to validate end-to-end connectivity." -ForegroundColor Yellow
