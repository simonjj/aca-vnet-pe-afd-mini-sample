# Test/Validate AFD + ACA (Custom VNET + Private Endpoint) Deployment
# Usage: .\test.ps1 [-ResourceGroup <name>]

param(
    [string]$ResourceGroup = "afd-aca-vnet-1"
)

$ErrorActionPreference = "Stop"
$passed = 0
$failed = 0

function Test-Step {
    param([string]$Name, [scriptblock]$Test)
    Write-Host "  [$Name] " -NoNewline
    try {
        $result = & $Test
        if ($result) {
            Write-Host "PASS" -ForegroundColor Green
            $script:passed++
        } else {
            Write-Host "FAIL" -ForegroundColor Red
            $script:failed++
        }
    } catch {
        Write-Host "FAIL - $_" -ForegroundColor Red
        $script:failed++
    }
}

Write-Host "=== AFD + ACA Validation ===" -ForegroundColor Cyan
Write-Host ""

# Get deployment outputs
$envName = az containerapp env list --resource-group $ResourceGroup --query "[0].name" -o tsv
$appName = az containerapp list --resource-group $ResourceGroup --query "[0].name" -o tsv

Write-Host "--- Infrastructure Checks ---" -ForegroundColor Yellow

Test-Step "ACA Environment exists" {
    $env = az containerapp env show --name $envName --resource-group $ResourceGroup --output json 2>$null | ConvertFrom-Json
    $null -ne $env
}

Test-Step "ACA Environment uses custom VNET" {
    $env = az containerapp env show --name $envName --resource-group $ResourceGroup --output json | ConvertFrom-Json
    $null -ne $env.properties.vnetConfiguration.infrastructureSubnetId
}

Test-Step "Public network access is disabled" {
    $env = az containerapp env show --name $envName --resource-group $ResourceGroup --output json | ConvertFrom-Json
    $env.properties.publicNetworkAccess -eq "Disabled"
}

Test-Step "Container App exists and has ingress" {
    $app = az containerapp show --name $appName --resource-group $ResourceGroup --output json | ConvertFrom-Json
    $null -ne $app.properties.configuration.ingress.fqdn
}

Write-Host ""
Write-Host "--- Private Endpoint Checks ---" -ForegroundColor Yellow

Test-Step "Private endpoint connections exist" {
    $connections = az network private-endpoint-connection list `
        --name $envName --resource-group $ResourceGroup `
        --type Microsoft.App/managedEnvironments --output json | ConvertFrom-Json
    $connections.Count -gt 0
}

Test-Step "All PE connections approved" {
    $connections = az network private-endpoint-connection list `
        --name $envName --resource-group $ResourceGroup `
        --type Microsoft.App/managedEnvironments --output json | ConvertFrom-Json
    $pending = $connections | Where-Object { $_.properties.privateLinkServiceConnectionState.status -ne "Approved" }
    $pending.Count -eq 0
}

Write-Host ""
Write-Host "--- Azure Front Door Checks ---" -ForegroundColor Yellow

$afdProfile = az afd profile list --resource-group $ResourceGroup --query "[0].name" -o tsv

Test-Step "AFD Profile exists (Premium)" {
    $profile = az afd profile show --profile-name $afdProfile --resource-group $ResourceGroup --output json | ConvertFrom-Json
    $profile.sku.name -eq "Premium_AzureFrontDoor"
}

$afdEndpoint = az afd endpoint list --profile-name $afdProfile --resource-group $ResourceGroup --query "[0].name" -o tsv
$afdHostname = az afd endpoint show --endpoint-name $afdEndpoint --profile-name $afdProfile --resource-group $ResourceGroup --query "hostName" -o tsv

Test-Step "AFD Endpoint is enabled" {
    $ep = az afd endpoint show --endpoint-name $afdEndpoint --profile-name $afdProfile --resource-group $ResourceGroup --output json | ConvertFrom-Json
    $ep.properties.enabledState -eq "Enabled"
}

Write-Host ""
Write-Host "--- Connectivity Test ---" -ForegroundColor Yellow

$acaFqdn = az containerapp show --name $appName --resource-group $ResourceGroup --query "properties.configuration.ingress.fqdn" -o tsv

Test-Step "Direct ACA access blocked (public disabled)" {
    try {
        $response = Invoke-WebRequest -Uri "https://$acaFqdn" -TimeoutSec 10 -UseBasicParsing -ErrorAction SilentlyContinue
        $false  # Should NOT succeed
    } catch {
        $true   # Expected: connection refused/timeout
    }
}

Test-Step "AFD endpoint returns 200 OK" {
    $maxRetries = 6
    $retryDelay = 30
    for ($i = 1; $i -le $maxRetries; $i++) {
        try {
            $response = Invoke-WebRequest -Uri "https://$afdHostname" -TimeoutSec 15 -UseBasicParsing -ErrorAction Stop
            if ($response.StatusCode -eq 200) { return $true }
        } catch {
            if ($i -lt $maxRetries) {
                Write-Host "" -NoNewline
                Write-Host "  (retry $i/$maxRetries, waiting ${retryDelay}s...)" -ForegroundColor DarkGray -NoNewline
                Start-Sleep -Seconds $retryDelay
            }
        }
    }
    return $false
}

Write-Host ""
Write-Host "=== Results: $passed passed, $failed failed ===" -ForegroundColor $(if ($failed -eq 0) { "Green" } else { "Red" })
