// =============================================================================
// AFD + ACA (Custom VNET) + Private Endpoint — Full Deployment
// =============================================================================
// This template deploys:
//   1. Virtual Network with two subnets (ACA infra + PE)
//   2. ACA Workload Profile Environment in a custom/self-managed VNET
//   3. A sample Container App with external ingress
//   4. Private Endpoint to the ACA environment (from PE subnet)
//   5. Private DNS Zone for ACA private link
//   6. Azure Front Door Premium with shared private link to ACA
//   7. Route from AFD endpoint to ACA origin
// =============================================================================

@description('Location for all resources')
param location string = resourceGroup().location

@description('Base name prefix for resources')
param baseName string = 'afdaca'

@description('Docker image to deploy')
param image string = 'mcr.microsoft.com/k8se/quickstart:latest'

// Derived names
var uniqueSuffix = uniqueString(resourceGroup().id)
var vnetName = '${baseName}-vnet'
var acaSubnetName = 'aca-infra'
var peSubnetName = 'pe-subnet'
var environmentName = '${baseName}-env'
var containerAppName = '${baseName}-app'
var privateEndpointName = '${baseName}-pe'
var privateDnsZoneName = 'privatelink.${location}.azurecontainerapps.io'
var frontDoorProfileName = '${baseName}-afd'
var frontDoorEndpointName = '${baseName}-${uniqueSuffix}'
var frontDoorOriginGroupName = 'aca-origin-group'
var frontDoorOriginName = 'aca-origin'
var frontDoorRouteName = 'aca-route'

// =============================================================================
// 1. Virtual Network with two subnets
// =============================================================================
resource vnet 'Microsoft.Network/virtualNetworks@2024-03-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.0.0.0/16'
      ]
    }
    subnets: [
      {
        // ACA infrastructure subnet — delegated to Microsoft.App/environments
        name: acaSubnetName
        properties: {
          addressPrefix: '10.0.0.0/23'
          delegations: [
            {
              name: 'Microsoft.App.environments'
              properties: {
                serviceName: 'Microsoft.App/environments'
              }
            }
          ]
        }
      }
      {
        // Private endpoint termination subnet
        name: peSubnetName
        properties: {
          addressPrefix: '10.0.2.0/24'
        }
      }
    ]
  }
}

// =============================================================================
// 2. ACA Workload Profile Environment — Custom VNET
// =============================================================================
resource containerAppEnv 'Microsoft.App/managedEnvironments@2024-02-02-preview' = {
  name: environmentName
  location: location
  properties: {
    vnetConfiguration: {
      infrastructureSubnetId: vnet.properties.subnets[0].id
      internal: false
    }
    publicNetworkAccess: 'Disabled'
    workloadProfiles: [
      {
        workloadProfileType: 'Consumption'
        name: 'Consumption'
      }
    ]
  }
}

// =============================================================================
// 3. Container App
// =============================================================================
resource containerApp 'Microsoft.App/containerApps@2024-02-02-preview' = {
  name: containerAppName
  location: location
  properties: {
    environmentId: containerAppEnv.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true
        targetPort: 80
        transport: 'Auto'
      }
    }
    template: {
      containers: [
        {
          name: containerAppName
          image: image
          resources: {
            #disable-next-line BCP036
            cpu: '0.5'
            memory: '1Gi'
          }
        }
      ]
    }
  }
}

// =============================================================================
// 4. Private Endpoint (from PE subnet to ACA environment)
// =============================================================================
resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-03-01' = {
  name: privateEndpointName
  location: location
  properties: {
    subnet: {
      id: vnet.properties.subnets[1].id
    }
    privateLinkServiceConnections: [
      {
        name: '${containerAppName}-pe-connection'
        properties: {
          privateLinkServiceId: containerAppEnv.id
          groupIds: [
            'managedEnvironments'
          ]
          privateLinkServiceConnectionState: {
            actionsRequired: 'None'
            status: 'Approved'
          }
        }
      }
    ]
  }
}

// =============================================================================
// 5. Private DNS Zone + VNET Link + A Record
// =============================================================================
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: privateDnsZoneName
  location: 'global'
  dependsOn: [
    vnet
  ]
}

resource privateDnsVnetLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: '${vnetName}-dns-link'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnet.id
    }
  }
}

// NOTE: DNS A record is created post-deployment via az cli in deploy.ps1
// because the record name depends on runtime properties (defaultDomain, PE IP).

// =============================================================================
// 6. Azure Front Door Premium
// =============================================================================
resource frontDoorProfile 'Microsoft.Cdn/profiles@2021-06-01' = {
  name: frontDoorProfileName
  location: 'global'
  sku: {
    name: 'Premium_AzureFrontDoor'
  }
}

resource frontDoorEndpoint 'Microsoft.Cdn/profiles/afdEndpoints@2021-06-01' = {
  name: frontDoorEndpointName
  parent: frontDoorProfile
  location: 'global'
  properties: {
    enabledState: 'Enabled'
  }
}

resource frontDoorOriginGroup 'Microsoft.Cdn/profiles/originGroups@2021-06-01' = {
  name: frontDoorOriginGroupName
  parent: frontDoorProfile
  properties: {
    loadBalancingSettings: {
      sampleSize: 4
      successfulSamplesRequired: 3
      additionalLatencyInMilliseconds: 50
    }
    healthProbeSettings: null
  }
}

resource frontDoorOrigin 'Microsoft.Cdn/profiles/originGroups/origins@2024-09-01' = {
  name: frontDoorOriginName
  parent: frontDoorOriginGroup
  properties: {
    hostName: containerApp.properties.configuration.ingress.fqdn
    originHostHeader: containerApp.properties.configuration.ingress.fqdn
    priority: 1
    weight: 500
    sharedPrivateLinkResource: {
      groupId: 'managedEnvironments'
      privateLink: {
        id: containerAppEnv.id
      }
      privateLinkLocation: location
      requestMessage: 'AFD Private Link Request'
      status: 'Approved'
    }
  }
}

resource frontDoorRoute 'Microsoft.Cdn/profiles/afdEndpoints/routes@2021-06-01' = {
  name: frontDoorRouteName
  parent: frontDoorEndpoint
  dependsOn: [
    frontDoorOrigin
  ]
  properties: {
    originGroup: {
      id: frontDoorOriginGroup.id
    }
    supportedProtocols: [
      'Http'
      'Https'
    ]
    patternsToMatch: [
      '/*'
    ]
    forwardingProtocol: 'MatchRequest'
    linkToDefaultDomain: 'Enabled'
    httpsRedirect: 'Enabled'
  }
}

// =============================================================================
// 7. Approve AFD Private Endpoint Connection
// =============================================================================
// NOTE: AFD PE approval is handled post-deployment via az cli in deploy.ps1
// because Bicep cannot iterate over runtime PE connection properties.

// =============================================================================
// Outputs
// =============================================================================
output afdEndpointHostname string = frontDoorEndpoint.properties.hostName
output containerAppFqdn string = containerApp.properties.configuration.ingress.fqdn
output environmentName string = containerAppEnv.name
output vnetId string = vnet.id
output vnetName string = vnet.name
output privateDnsZoneName string = privateDnsZone.name
