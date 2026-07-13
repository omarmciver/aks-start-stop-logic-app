# aks-start-stop-schedule (Bicep)

A self-contained Bicep template that schedules **Azure Logic Apps** to **start** and **stop** every AKS cluster in a resource group on a recurring weekly schedule. Cloud-native and agentless — no automation account, runbook, or self-hosted runner.

Deploys at **resource-group scope**. Distilled from an internal Mode3 Terraform stack and generalised for any subscription / resource group / cluster.

## Which variant?

The **default** (root `main.bicep`) is the **Consumption** Logic App — cheapest and simplest. Two alternatives exist for when Consumption is blocked by policy, or when you want to reuse dedicated compute:

| Variant | Where | Hosting | Cost | Use when |
|---|---|---|---|---|
| **Consumption** (default) | root `main.bicep` | Multi-tenant `Microsoft.Logic/workflows` + ARM connector | Pay-per-run (≈ $0 at 2 runs/day) | The normal choice |
| **Automation runbook** | [omarmciver/aks-start-stop-automation](https://github.com/omarmciver/aks-start-stop-automation) | Automation Account, **Free** tier | Free (500 job-min/mo) | Consumption **or** managed connectors are blocked, and you just want free + simple |
| **Function App (B1)** | [omarmciver/aks-start-stop-functions](https://github.com/omarmciver/aks-start-stop-functions) | Function App on **Basic B1** (timer) | ~$13/mo (amortizable) | Consumption **and** Automation are blocked; **B1 is the lowest plan you're allowed** |
| **Logic Apps Standard** | [`standard/`](./standard) | Workflow Standard **WS1** plan | ~$175/mo dedicated (amortizable) | You already run a WS1 plan, or must stay on single-tenant Logic Apps |

> **Does the WS1 math add up?** A dedicated WS1 plan is **~$175/mo** — never worth it for *just* this scheduler (Consumption is ≈ $0 and the Automation variant is free). It only pays off when you **attach to a Workflow Standard plan you already run** (marginal cost ≈ $0, and one plan hosts many workflows) or you're already committed to single-tenant Logic Apps. The [`standard/`](./standard) option therefore supports **reusing an existing plan** (`existingHostingPlanId`) as well as creating one. If you simply need "Consumption is blocked, give me free," use the **Automation runbook** instead.

## What it creates

| Resource | Count | Purpose |
|---|---|---|
| `Microsoft.Web/connections` (`arm`) | 1 | Shared ARM connector |
| `Microsoft.Logic/workflows` | up to 2 | One `Start` workflow, one `Stop` workflow (system-assigned identity) |
| `Microsoft.Authorization/roleAssignments` | optional | Lets each identity list + start/stop the clusters |

Each workflow runs as its own managed identity and calls the ARM control plane directly:

```
GET   /subscriptions/{sub}/resourceGroups/{rg}/resources              # list
Query where type == 'Microsoft.ContainerService/managedClusters'      # filter
POST  {clusterId}/start|stop?api-version=...                          # act, per cluster
```

## Deploy

```bash
# Using the example parameter file
az deployment group create \
  --resource-group rg-my-aks \
  --template-file main.bicep \
  --parameters main.bicepparam

# Or inline
az deployment group create -g rg-my-aks -f main.bicep \
  -p timeZone='Eastern Standard Time' startHour=8 stopHour=18
```

> The deploying principal needs rights to create role assignments (Owner or User Access Administrator on the RG). If it doesn't, deploy with `createRoleAssignment=false` and grant the rights to the identities yourself (see `managedIdentityPrincipalIds` output).

## Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `location` | string | `resourceGroup().location` | Region for the Logic Apps + ARM connection. |
| `namePrefix` | string | `aks-scheduler` | Prefix for created names (`<prefix>-Start` / `<prefix>-Stop`). |
| `timeZone` | string | `UTC` | **Windows** tz ID (e.g. `GMT Standard Time`, `Central Standard Time`). |
| `startHour` | int (0–23) | `8` | Hour to start. |
| `stopHour` | int (0–23) | `18` | Hour to stop. |
| `onTheseDays` | array | Mon–Fri | Days the schedule runs. |
| `enableStart` / `enableStop` | bool | `true` | Toggle each workflow. |
| `triggerStartTime` | string | `2024-01-01T00:00:00Z` | Recurrence anchor (RFC3339). |
| `aksApiVersion` | string | `2023-01-01` | API version for the start/stop action. |
| `resourcesApiVersion` | string | `2021-04-01` | API version for the RG resource list. |
| `createRoleAssignment` | bool | `true` | Auto-assign RBAC to the identities. |
| `roleDefinitionIds` | array | `[Reader, AKS Contributor]` | Built-in role **GUIDs** granted to each identity. |
| `tags` | object | `{}` | Tags on the Logic Apps. |

## Outputs

| Name | Description |
|---|---|
| `logicAppNames` | Names of the created workflows. |
| `managedIdentityPrincipalIds` | Principal IDs of the workflow managed identities. |
| `apiConnectionId` | ID of the shared ARM connection. |

## RBAC

Each identity needs to (a) list resources in the RG and (b) call the AKS start/stop action.

By default the template grants 
- **Reader** (`acdd72a7-3385-48ef-bd42-f606fba81ae7`)
- **Azure Kubernetes Service Contributor Role** (`ed7f3fbd-7b88-4dd4-9017-9adb7ce333f8`)
at the resource-group scope.

AKS Contributor includes `Microsoft.ContainerService/managedClusters/*`, covering `start/action` and `stop/action`.

## Notes

- **Time zones are Windows IDs**, not IANA (`America/Chicago` → `Central Standard Time`).
- The schedule sweeps the **whole resource group** — every AKS cluster in it is started/stopped. Isolate exceptions in another RG.
- **Cloud-agnostic:** the ARM endpoint comes from `environment()`, so it works in sovereign clouds (Gov/China), not just public.
- **Stopped cost:** a stopped cluster still bills for attached disks/IPs; you save the node-pool compute and the control plane is paused.
- Idempotent: starting a running cluster (or stopping a stopped one) is a no-op.
