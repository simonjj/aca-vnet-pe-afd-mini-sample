# AFD + ACA with Custom VNET and Private Endpoint

This sample demonstrates how to connect **Azure Front Door (Premium)** to an **Azure Container Apps** environment that uses a **self-managed/custom Virtual Network** via **Private Link**.

> **Background**: The official documentation shows AFD + ACA Private Link with managed networking (no custom VNET). Customers have reported issues when using a custom/self-managed VNET. This sample provides a working reference for that scenario.

## Architecture

```
Internet
    │
    ▼
┌──────────────────────────┐
│  Azure Front Door        │
│  (Premium SKU)           │
│  Endpoint: *.azurefd.net │
└──────────┬───────────────┘
           │ Shared Private Link
           │ (groupId: managedEnvironments)
           ▼
┌──────────────────────────────────────────────┐
│  ACA Managed Environment                     │
│  (publicNetworkAccess: Disabled)             │
│                                              │
│  ┌──────────────────────────┐                │
│  │  Container App           │                │
│  │  (ingress: external)     │                │
│  │  Port 80                 │                │
│  └──────────────────────────┘                │
│                                              │
│  VNET: 10.0.0.0/16                           │
│  ├── aca-infra: 10.0.0.0/23  (delegated)    │
│  └── pe-subnet: 10.0.2.0/24  (PE)           │
│                                              │
│  Private Endpoint ──► PE Subnet              │
│  Private DNS Zone                            │
│    privatelink.<region>.azurecontainerapps.io │
└──────────────────────────────────────────────┘
```

### Key Design Decisions

| Decision | Value | Why |
|----------|-------|-----|
| ACA Subnet Size | `/23` | Allows room for scaling; minimum is `/27` for workload profiles |
| PE Subnet | Separate `/24` | Private endpoints cannot share the delegated ACA subnet |
| AFD SKU | Premium | Private Link origins require Premium tier |
| `publicNetworkAccess` | Disabled | Ensures all traffic must flow through PE / AFD |
| `internal` | `false` | Ingress FQDN is still generated; access is controlled by PE + public access toggle |
| Workload Profile | Consumption | Simplest profile; private endpoints require workload profile environments |

## Prerequisites

- Azure CLI >= 2.60 with the `containerapp` extension
- An Azure subscription with Contributor access
- PowerShell 7+ (or adapt the scripts for bash)

```powershell
az upgrade
az extension add --name containerapp --upgrade --allow-preview true
az login
```

## Quick Start

```powershell
# Deploy everything (takes ~10-15 min)
.\deploy.ps1

# Validate end-to-end
.\test.ps1
```

### Custom Parameters

```powershell
# Use a different resource group or location
.\deploy.ps1 -ResourceGroup "afd-aca-vnet-2" -Location "westeurope"
```

## Files

| File | Description |
|------|-------------|
| `main.bicep` | Complete infrastructure: VNET, ACA env, Container App, PE, DNS, AFD |
| `modules/approve-pe.bicep` | Helper module to auto-approve pending PE connections |
| `deploy.ps1` | Deployment script (creates RG, deploys bicep) |
| `test.ps1` | Validation script (infrastructure checks + connectivity test) |

## What Gets Deployed

| Resource | Type | Notes |
|----------|------|-------|
| VNET | `Microsoft.Network/virtualNetworks` | 10.0.0.0/16 with 2 subnets |
| ACA Environment | `Microsoft.App/managedEnvironments` | Custom VNET, public access disabled |
| Container App | `Microsoft.App/containerApps` | Quickstart image, external ingress |
| Private Endpoint | `Microsoft.Network/privateEndpoints` | Connects PE subnet → ACA environment |
| Private DNS Zone | `Microsoft.Network/privateDnsZones` | `privatelink.<region>.azurecontainerapps.io` |
| DNS Zone VNET Link | VNet-DNS link | Enables resolution from within the VNET |
| DNS A Record | A record | Maps ACA default domain to PE private IP |
| AFD Profile | `Microsoft.Cdn/profiles` | Premium SKU |
| AFD Endpoint | `Microsoft.Cdn/profiles/afdEndpoints` | Public entry point |
| AFD Origin Group | Origin group | Load balancing settings |
| AFD Origin | Origin with shared PE | Connects AFD → ACA via Private Link |
| AFD Route | Route | Maps `/*` to the origin group |

## Troubleshooting

### AFD returns 503 or timeout
1. **Check PE approval**: AFD creates its own PE connection that must be approved.
   ```powershell
   az network private-endpoint-connection list `
       --name <env-name> --resource-group <rg> `
       --type Microsoft.App/managedEnvironments
   ```
   Approve any pending connections:
   ```powershell
   az network private-endpoint-connection approve --id <connection-resource-id>
   ```

2. **Wait for propagation**: AFD global deployment takes 5-10 minutes after PE approval.

3. **Check origin health**:
   ```powershell
   az afd origin show --origin-name aca-origin `
       --origin-group-name aca-origin-group `
       --profile-name <afd-profile> `
       --resource-group <rg>
   ```

### DNS resolution issues
- Verify the Private DNS zone has the correct A record pointing to the PE IP.
- Ensure the DNS zone is linked to the correct VNET.

### Container App not reachable
- Verify ingress is set to `external` with `targetPort: 80`.
- Verify the ACA environment shows `provisioningState: Succeeded`.

## Clean Up

```powershell
az group delete --name afd-aca-vnet-1 --yes --no-wait
```

## References

- [Integrate ACA with Azure Front Door (Private Link)](https://learn.microsoft.com/en-us/azure/container-apps/how-to-integrate-with-azure-front-door)
- [Use a Private Endpoint with ACA](https://learn.microsoft.com/en-us/azure/container-apps/how-to-use-private-endpoint)
- [ACA Custom VNETs](https://learn.microsoft.com/en-us/azure/container-apps/custom-virtual-networks)
- [ACA Bicep Templates (Microsoft)](https://github.com/microsoft/azure-container-apps/tree/main/templates/bicep/privateEndpointFrontDoor)
