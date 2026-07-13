using 'main.bicep'

param namePrefix = 'aks-scheduler'

// RECOMMENDED: reuse a Workflow Standard plan you already pay for — this is what
// makes the WS1 math add up (marginal cost ≈ $0; one plan hosts many apps).
// Uncomment and set to your plan's resource ID:
// param existingHostingPlanId = '/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Web/serverfarms/<plan>'
//
// Leave it unset to create a NEW dedicated WS1 plan (~$175/mo — rarely worth it
// for just this scheduler; see README).

param aksApiVersion = '2023-01-01'
param resourcesApiVersion = '2021-04-01'
