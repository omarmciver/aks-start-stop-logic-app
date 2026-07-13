#!/usr/bin/env bash
#
# Deploy the Logic Apps STANDARD (WS1) AKS start/stop scheduler end to end:
#   1. deploy the infra (main.bicep) — plan (or reuse) + storage + app + RBAC
#   2. zip the workflow artifacts (host.json + Start/ + Stop/)
#   3. push them to the Standard Logic App via Kudu zip deploy
#
# Usage:
#   ./deploy.sh <resource-group> [existingHostingPlanId]
#
# Examples:
#   ./deploy.sh rg-my-aks
#   ./deploy.sh rg-my-aks /subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Web/serverfarms/<plan>
#
set -euo pipefail

RG="${1:-}"
PLAN_ID="${2:-}"

if [[ -z "$RG" ]]; then
  echo "Usage: $0 <resource-group> [existingHostingPlanId]" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> [1/3] Deploying infra to resource group '$RG'..."
deploy_args=(-g "$RG" -f "$SCRIPT_DIR/main.bicep")
if [[ -n "$PLAN_ID" ]]; then
  echo "    Reusing existing plan: $PLAN_ID"
  deploy_args+=(-p "existingHostingPlanId=$PLAN_ID")
else
  echo "    No existing plan supplied — a new WS1 plan (~\$175/mo) will be created."
fi

logic_app_name="$(az deployment group create "${deploy_args[@]}" \
  --query 'properties.outputs.logicAppName.value' -o tsv)"

if [[ -z "$logic_app_name" ]]; then
  echo "ERROR: could not read logicAppName from deployment outputs." >&2
  exit 1
fi
echo "    Logic App: $logic_app_name"

echo "==> [2/3] Packaging workflow artifacts..."
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
zip_path="$tmp_dir/standard.zip"
( cd "$SCRIPT_DIR" && zip -r "$zip_path" host.json Start Stop >/dev/null )

echo "==> [3/3] Zip-deploying artifacts to '$logic_app_name'..."
az logicapp deployment source config-zip -g "$RG" -n "$logic_app_name" --src "$zip_path"

echo
echo "Done. Next: open the Logic App in the portal, confirm the Start/Stop workflows"
echo "are enabled, and sanity-check the next scheduled run time."
