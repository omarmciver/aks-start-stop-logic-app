metadata description = 'Logic Apps STANDARD (single-tenant) variant of the AKS start/stop scheduler. Hosts on a Workflow Standard WS1 plan (created or reused) and runs the same list -> filter -> start/stop logic via built-in HTTP + managed identity. Deploy the infra here, then zip-deploy the workflow artifacts in this folder. Deploy at resource-group scope.'

targetScope = 'resourceGroup'

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@description('Region for the Logic App, plan and storage.')
param location string = resourceGroup().location

@description('Prefix for created resource names.')
param namePrefix string = 'aks-scheduler'

@description('Resource ID of an EXISTING Workflow Standard plan to host this app on (makes the cost math work — one WS1 plan hosts many apps). Leave empty to create a new WS1 plan.')
param existingHostingPlanId string = ''

@description('ARM API version for the AKS start/stop action. Surfaced to the workflow as an app setting.')
param aksApiVersion string = '2023-01-01'

@description('ARM API version for the resource-group resource list call. Surfaced to the workflow as an app setting.')
param resourcesApiVersion string = '2021-04-01'

@description('Assign roles to the Logic App managed identity so it can list and start/stop the clusters. Set false to manage RBAC yourself.')
param createRoleAssignment bool = true

@description('Built-in role definition GUIDs granted to the managed identity (default: least privilege for this task).')
param roleDefinitionIds array = [
  'acdd72a7-3385-48ef-bd42-f606fba81ae7' // Reader - list resources in the RG
  'ed7f3fbd-7b88-4dd4-9017-9adb7ce333f8' // Azure Kubernetes Service Contributor Role - start/stop
]

@description('Tags applied to created resources.')
param tags object = {}

// ---------------------------------------------------------------------------
// Variables
// ---------------------------------------------------------------------------

var createPlan = empty(existingHostingPlanId)
var storageAccountName = 'st${uniqueString(resourceGroup().id, namePrefix)}'
var hostingPlanName = '${namePrefix}-ws1-plan'
var logicAppName = '${namePrefix}-std-${uniqueString(resourceGroup().id)}'

// Cloud-agnostic storage connection string (works in sovereign clouds via environment()).
var storageConnectionString = 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}'

// ---------------------------------------------------------------------------
// Storage (required by the single-tenant workflow runtime)
// ---------------------------------------------------------------------------

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
  }
}

// ---------------------------------------------------------------------------
// Workflow Standard (WS1) plan — created only when no existing plan is supplied
// ---------------------------------------------------------------------------

resource hostingPlan 'Microsoft.Web/serverfarms@2024-04-01' = if (createPlan) {
  name: hostingPlanName
  location: location
  tags: tags
  sku: {
    name: 'WS1'
    tier: 'WorkflowStandard'
    size: 'WS1'
    family: 'WS'
    capacity: 1
  }
  kind: 'elastic'
  properties: {
    elasticScaleEnabled: true
    maximumElasticWorkerCount: 20
    reserved: false
  }
}

// ---------------------------------------------------------------------------
// Standard Logic App (single-tenant) with a system-assigned managed identity
// ---------------------------------------------------------------------------

resource logicApp 'Microsoft.Web/sites@2024-04-01' = {
  name: logicAppName
  location: location
  tags: tags
  kind: 'functionapp,workflowapp'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    httpsOnly: true
    serverFarmId: createPlan ? hostingPlan.id : existingHostingPlanId
    clientAffinityEnabled: false
    siteConfig: {
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: [
        // --- workflow runtime (mandatory; app won't start without these) ---
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'node' }
        { name: 'WEBSITE_NODE_DEFAULT_VERSION', value: '~20' }
        { name: 'APP_KIND', value: 'workflowapp' }
        { name: 'AzureWebJobsStorage', value: storageConnectionString }
        { name: 'WEBSITE_CONTENTAZUREFILECONNECTIONSTRING', value: storageConnectionString }
        { name: 'AzureFunctionsJobHost__extensionBundle__id', value: 'Microsoft.Azure.Functions.ExtensionBundle.Workflows' }
        { name: 'AzureFunctionsJobHost__extensionBundle__version', value: '[1.*, 2.0.0)' }
        // --- ARM targeting consumed by the workflows via appsetting() ---
        // ARM_RESOURCE_MANAGER keeps its trailing slash: used both as the MSI
        // audience (slash required) and as the URI base (see workflow.json).
        { name: 'ARM_RESOURCE_MANAGER', value: environment().resourceManager }
        { name: 'SUBSCRIPTION_ID', value: subscription().subscriptionId }
        { name: 'RESOURCE_GROUP', value: resourceGroup().name }
        { name: 'AKS_API_VERSION', value: aksApiVersion }
        { name: 'RESOURCES_API_VERSION', value: resourcesApiVersion }
      ]
    }
  }
}

// ---------------------------------------------------------------------------
// RBAC: let the managed identity list + start/stop the clusters in this RG
// ---------------------------------------------------------------------------

resource roleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for roleId in (createRoleAssignment ? roleDefinitionIds : []): {
    name: guid(resourceGroup().id, logicApp.id, roleId)
    scope: resourceGroup()
    properties: {
      principalId: logicApp.identity.principalId
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleId)
      principalType: 'ServicePrincipal'
    }
  }
]

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

@description('Name of the Standard Logic App — pass to `az logicapp deployment source config-zip -n`.')
output logicAppName string = logicApp.name

@description('Principal ID of the managed identity (grant RBAC to this if createRoleAssignment=false).')
output managedIdentityPrincipalId string = logicApp.identity.principalId

@description('Resource ID of the hosting plan actually used (created or reused).')
output hostingPlanId string = createPlan ? hostingPlan.id : existingHostingPlanId

@description('Next step: zip the artifacts and deploy them.')
output deployArtifactsCommand string = 'cd standard && zip -r ../standard.zip host.json Start Stop && cd .. && az logicapp deployment source config-zip -g ${resourceGroup().name} -n ${logicApp.name} --src standard.zip'
