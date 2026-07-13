# AKS start/stop — Logic Apps **Standard** (WS1) variant

The single-tenant sibling of the root [Consumption template](../README.md). Same logic (`Recurrence → list RG → filter managedClusters → start/stop each`), but it runs as a **Standard** Logic App on a **Workflow Standard (WS1)** plan instead of multi-tenant Consumption — and uses **built-in HTTP + managed identity** instead of the ARM managed connector, so there are **no `Microsoft.Web/connections`** at all.

Use this only when the [cost math](#does-the-ws1-math-add-up) works.

## Does the WS1 math add up?

Be honest with yourself before deploying this:

| Option | Monthly cost for *this* scheduler |
|---|---|
| Consumption (root template) | ≈ **$0** (pay-per-run, 2 runs/day) |
| [Automation runbook](https://github.com/omarmciver/aks-start-stop-automation) | **$0** (Free tier, 500 job-min/mo) |
| **Standard on a NEW WS1 plan** | **~$175/mo** (1 vCPU / 3.5 GB, dedicated) |
| **Standard on an EXISTING WS1 plan** | **≈ $0 marginal** (one plan hosts many apps) |

A dedicated WS1 plan is **never** worth ~$175/mo for two HTTP calls a day. It **only adds up when**:

1. **You already run a Workflow Standard plan** for other Standard Logic Apps → deploy onto it with `existingHostingPlanId` and the marginal cost is ≈ $0. **This is the intended path.**
2. **Both Consumption and Automation are policy-blocked** and you're mandated onto single-tenant Logic Apps.
3. You're **consolidating many workflows** and can amortize the $175 across dozens of them.

If you just need "Consumption is blocked, give me free and simple" → use the **[Automation runbook variant](https://github.com/omarmciver/aks-start-stop-automation)** instead.

## What it creates

| Resource | Count | Notes |
|---|---|---|
| `Microsoft.Storage/storageAccounts` | 1 | Required by the single-tenant runtime (state/artifacts) |
| `Microsoft.Web/serverfarms` (WS1) | 0 or 1 | Created only if `existingHostingPlanId` is empty |
| `Microsoft.Web/sites` (`functionapp,workflowapp`) | 1 | The Standard Logic App, system-assigned identity |
| `Microsoft.Authorization/roleAssignments` | optional | Reader + AKS Contributor on the RG |

The workflow definitions (`Start`, `Stop`) are **app content**, not ARM resources — they live in this folder as `workflow.json` files and are zip-deployed after the infra.

## Deploy (two steps)

Standard Logic Apps separate **infra** (Bicep) from **workflow artifacts** (zip).

**1 — Infra.** Create (or reuse) the plan + storage + app + RBAC:

```bash
# Create a new WS1 plan:
az deployment group create -g rg-my-aks -f standard/main.bicep

# …or reuse a plan you already pay for (the cost-effective path):
az deployment group create -g rg-my-aks -f standard/main.bicep \
  -p existingHostingPlanId='/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Web/serverfarms/<plan>'
```

Grab the app name from the output (`logicAppName`).

**2 — Artifacts.** Zip `host.json` + the workflow folders and push them:

```bash
cd standard && zip -r ../standard.zip host.json Start Stop && cd ..
az logicapp deployment source config-zip -g rg-my-aks -n <logicAppName> --src standard.zip
```

> The exact one-liner (with your app name substituted) is emitted as the `deployArtifactsCommand` deployment output.

## Set your schedule

The schedule is **in the workflow files** (Standard has no Bicep schedule params). Edit the `recurrence` block in **`Start/workflow.json`** and **`Stop/workflow.json`** *before* zipping:

```jsonc
"recurrence": {
  "frequency": "Week",
  "interval": 1,
  "timeZone": "UTC",                 // Windows tz ID, e.g. "Central Standard Time"
  "schedule": {
    "hours": [ 8 ],                  // Start=8, Stop=18 by default
    "weekDays": [ "Monday", "Tuesday", "Wednesday", "Thursday", "Friday" ]
  }
}
```

Everything else (subscription, resource group, API versions, ARM endpoint) is injected by Bicep as **app settings** and read via `appsetting(...)`, so the artifacts are portable — no per-subscription editing.

## Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `location` | string | `resourceGroup().location` | Region for app, plan, storage. |
| `namePrefix` | string | `aks-scheduler` | Prefix for created names. |
| `existingHostingPlanId` | string | `''` | Resource ID of a WS1 plan to reuse. Empty ⇒ create a new WS1. |
| `aksApiVersion` | string | `2023-01-01` | Surfaced to the workflow as `AKS_API_VERSION`. |
| `resourcesApiVersion` | string | `2021-04-01` | Surfaced as `RESOURCES_API_VERSION`. |
| `createRoleAssignment` | bool | `true` | Auto-assign RBAC to the identity. |
| `roleDefinitionIds` | array | `[Reader, AKS Contributor]` | Built-in role GUIDs. |
| `tags` | object | `{}` | Tags on created resources. |

## Notes

- **No managed connector.** Both the list (GET) and the start/stop (POST) use the built-in HTTP action with `authentication.type = ManagedServiceIdentity`. The ARM audience keeps its trailing slash (`https://management.azure.com/`) via the `ARM_RESOURCE_MANAGER` app setting — a missing slash breaks token validation.
- **Cloud-agnostic.** The ARM endpoint/audience come from `environment().resourceManager`, so it works in sovereign clouds too.
- **Least privilege.** Reader (list) + Azure Kubernetes Service Contributor (start/stop), scoped to the resource group.
- **Storage holds no cluster data** — only the Logic App's own run history/state.
