metadata description = 'Schedules Azure Logic Apps to start/stop every AKS cluster in this resource group on a weekly recurrence. Agentless, managed-identity based. Deploy at resource-group scope.'

targetScope = 'resourceGroup'

@description('Region for the Logic Apps and the ARM API connection.')
param location string = resourceGroup().location

@description('Prefix for created resource names. Logic Apps become <prefix>-Start / <prefix>-Stop.')
param namePrefix string = 'aks-scheduler'

@description('Windows time-zone ID (NOT IANA), e.g. UTC, GMT Standard Time, Central Standard Time, Pacific Standard Time.')
param timeZone string = 'UTC'

@description('Hour of day (0-23) to start the clusters.')
@minValue(0)
@maxValue(23)
param startHour int = 8

@description('Hour of day (0-23) to stop the clusters.')
@minValue(0)
@maxValue(23)
param stopHour int = 18

@description('Days the schedule runs.')
param onTheseDays array = [
  'Monday'
  'Tuesday'
  'Wednesday'
  'Thursday'
  'Friday'
]

@description('Create the start workflow.')
param enableStart bool = true

@description('Create the stop workflow.')
param enableStop bool = true

@description('RFC3339 timestamp the recurrence is anchored from.')
param triggerStartTime string = '2024-01-01T00:00:00Z'

@description('ARM API version for the AKS start/stop action.')
param aksApiVersion string = '2023-01-01'

@description('ARM API version for the resource-group resource list call.')
param resourcesApiVersion string = '2021-04-01'

@description('Assign roles to each workflow managed identity so it can list and start/stop the clusters. Set false to manage RBAC yourself.')
param createRoleAssignment bool = true

@description('Built-in role definition GUIDs granted to each managed identity (default: least privilege for this task).')
param roleDefinitionIds array = [
  'acdd72a7-3385-48ef-bd42-f606fba81ae7' // Reader - list resources in the RG
  'ed7f3fbd-7b88-4dd4-9017-9adb7ce333f8' // Azure Kubernetes Service Contributor Role - start/stop
]

@description('Tags applied to the Logic Apps.')
param tags object = {}

var jobs = [
  { name: 'Start', verb: 'start', hour: startHour, enabled: enableStart }
  { name: 'Stop', verb: 'stop', hour: stopHour, enabled: enableStop }
]
var activeJobs = filter(jobs, j => j.enabled)

var managedApiId = '${subscription().id}/providers/Microsoft.Web/locations/${location}/managedApis/arm'

// environment().resourceManager ends with '/' and AKS resource ids start with '/', so trim one to avoid '//' in the URI.
var armEndpoint = substring(environment().resourceManager, 0, max(0, length(environment().resourceManager) - 1))

resource armConnection 'Microsoft.Web/connections@2016-06-01' = {
  name: '${namePrefix}-arm'
  location: location
  properties: {
    displayName: 'ARM connector for AKS start/stop scheduler'
    api: {
      id: managedApiId
    }
  }
}

resource workflows 'Microsoft.Logic/workflows@2019-05-01' = [
  for job in activeJobs: {
    name: '${namePrefix}-${job.name}'
    location: location
    tags: tags
    identity: {
      type: 'SystemAssigned'
    }
    properties: {
      state: 'Enabled'
      parameters: {
        '$connections': {
          value: {
            arm: {
              connectionId: armConnection.id
              connectionName: 'arm'
              id: managedApiId
            }
          }
        }
      }
      definition: {
        '$schema': 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
        contentVersion: '1.0.0.0'
        parameters: {
          '$connections': {
            type: 'Object'
            defaultValue: {}
          }
        }
        triggers: {
          Recurrence: {
            type: 'Recurrence'
            recurrence: {
              frequency: 'Week'
              interval: 1
              timeZone: timeZone
              startTime: triggerStartTime
              schedule: {
                hours: [
                  job.hour
                ]
                weekDays: onTheseDays
              }
            }
          }
        }
        actions: {
          Get_Resource_Group_Resources: {
            type: 'ApiConnection'
            inputs: {
              host: {
                connection: {
                  name: '@parameters(\'$connections\')[\'arm\'][\'connectionId\']'
                }
              }
              method: 'get'
              path: '/subscriptions/${subscription().subscriptionId}/resourceGroups/${resourceGroup().name}/resources'
              queries: {
                'x-ms-api-version': resourcesApiVersion
              }
            }
          }
          Filter_AKS_clusters: {
            type: 'Query'
            inputs: {
              from: '@body(\'Get_Resource_Group_Resources\')?[\'value\']'
              where: '@equals(item()?[\'type\'], \'Microsoft.ContainerService/managedClusters\')'
            }
            runAfter: {
              Get_Resource_Group_Resources: [
                'Succeeded'
              ]
            }
          }
          Apply_to_AKS_clusters: {
            type: 'Foreach'
            foreach: '@body(\'Filter_AKS_clusters\')'
            actions: {
              Invoke_AKS_action: {
                type: 'Http'
                inputs: {
                  method: 'POST'
                  uri: '${armEndpoint}@{items(\'Apply_to_AKS_clusters\')?[\'id\']}/${job.verb}?api-version=${aksApiVersion}'
                  authentication: {
                    type: 'ManagedServiceIdentity'
                  }
                }
              }
            }
            runAfter: {
              Filter_AKS_clusters: [
                'Succeeded'
              ]
            }
          }
        }
      }
    }
  }
]

// Bicep has no nested for-loops, so flatten the (job x role) matrix with integer div/mod.
var rolesPerJob = length(roleDefinitionIds)
var roleAssignmentCount = createRoleAssignment ? length(activeJobs) * rolesPerJob : 0

resource roleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for i in range(0, roleAssignmentCount): {
    name: guid(resourceGroup().id, '${namePrefix}-${activeJobs[i / rolesPerJob].name}', roleDefinitionIds[i % rolesPerJob])
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionIds[i % rolesPerJob])
      principalId: workflows[i / rolesPerJob].identity.principalId
      principalType: 'ServicePrincipal'
    }
  }
]

output logicAppNames array = [for (job, i) in activeJobs: workflows[i].name]
output managedIdentityPrincipalIds array = [for (job, i) in activeJobs: workflows[i].identity.principalId]
output apiConnectionId string = armConnection.id
