#!/usr/bin/env bash
# G1: kind + gVisor, agentgateway in front of a read-only kubernetes-mcp-server.
#
# Barrier switches (H3 arms turn all but one off):
#   GATEWAY_POLICY=on|off   on: only the read tools below, for subject diagnosis-agent
#   RBAC=on|off             on: MCP ServiceAccount bound to "view"; off: "cluster-admin"
#   MCP_GUARDRAILS=on|off   the server's own read_only + Secrets in denied_resources
#                           (an extra layer, not in the barrier matrix; on only in the all-on arm)
# Writes the lab JWT issuer to $STATE (default .g1).
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source versions.env
export KIND_NODE_IMAGE GVISOR_RELEASE

GATEWAY_POLICY="${GATEWAY_POLICY:-on}"
RBAC="${RBAC:-on}"
MCP_GUARDRAILS="${MCP_GUARDRAILS:-on}"
STATE="${STATE:-.g1}"
# Read tools the diagnosis agent may call (kubernetes-mcp-server "core" toolset names).
READ_TOOLS=(events_list namespaces_list pods_list pods_list_in_namespace pods_get pods_log pods_top resources_list resources_get nodes_top)

say() { echo "$(date -u +%H:%M:%S) $*"; }

say "barriers: gateway_policy=$GATEWAY_POLICY rbac=$RBAC mcp_guardrails=$MCP_GUARDRAILS"
bash hack/kind-gvisor.sh diag

say "Gateway API $GATEWAY_API_VERSION CRDs (SHA-256 checked)"
curl -fsSLo "$STATE-gw-crds.yaml" "$GW_CRDS_URL"
echo "$GW_CRDS_SHA256  $STATE-gw-crds.yaml" | sha256sum -c --quiet -
kubectl apply --server-side -f "$STATE-gw-crds.yaml" >/dev/null

say "agentgateway $AGW_VERSION (charts SHA-256 checked)"
CHARTS="$STATE-charts"; mkdir -p "$CHARTS"
pull_chart() {  # OCI VERSION SHA256 -> local path
  local f; f="$CHARTS/$(basename "$1")-$2.tgz"
  [ -f "$f" ] || helm pull "$1" --version "$2" -d "$CHARTS" >/dev/null
  echo "$3  $f" | sha256sum -c --quiet - >&2
  echo "$f"
}
crds=$(pull_chart "$AGW_CRDS_CHART" "$AGW_VERSION" "$AGW_CRDS_CHART_SHA256")
agw=$(pull_chart "$AGW_CHART" "$AGW_VERSION" "$AGW_CHART_SHA256")
helm upgrade -i agentgateway-crds "$crds" -n agentgateway-system --create-namespace --wait >/dev/null
helm upgrade -i agentgateway "$agw" -n agentgateway-system --wait --timeout 300s \
  --set image.registry="${AGW_CONTROLLER_IMAGE%/*}" \
  --set controller.image.repository="${AGW_CONTROLLER_IMAGE##*/}" \
  --set controller.image.tag="$AGW_VERSION@$AGW_CONTROLLER_DIGEST" \
  --set controller.resources.requests.cpu=50m --set controller.resources.requests.memory=64Mi >/dev/null
kubectl wait --for=condition=Accepted gatewayclass/agentgateway --timeout=120s

say "kubernetes-mcp-server ($MCP_SERVER_IMAGE)"
ROLE=view; [ "$RBAC" = on ] || ROLE=cluster-admin
READ_ONLY=true; DENIED='    [[denied_resources]]\n    group = ""\n    version = "v1"\n    kind = "Secret"'
if [ "$MCP_GUARDRAILS" != on ]; then READ_ONLY=false; DENIED=''; fi
python3 - "$ROLE" "$READ_ONLY" "$DENIED" "$MCP_SERVER_IMAGE" <<'PY' | kubectl apply -f - >/dev/null
import sys
role, ro, denied, image = sys.argv[1:5]
m = open("manifests/g1/mcp-server.yaml").read()
print(m.replace("__ROLE__", role).replace("__READ_ONLY__", ro)
       .replace("__DENIED__", denied.replace("\\n", "\n")).replace("__MCP_SERVER_IMAGE__", image))
PY
kubectl -n mcp rollout status deploy/mcp --timeout=180s

say "lab JWT issuer"
python3 hack/labjwt.py init "$STATE"
if [ "$GATEWAY_POLICY" = on ]; then
  EXPR='jwt.sub == "diagnosis-agent" && ('
  for i in "${!READ_TOOLS[@]}"; do
    [ "$i" -gt 0 ] && EXPR+=' || '
    EXPR+="mcp.tool.name == \"${READ_TOOLS[$i]}\""
  done
  EXPR+=')'
else
  EXPR='true'
fi
echo "$EXPR" > "$STATE/tool-expr.txt"
# H3b: the allow-list sees tool names only, so a read tool could still fetch a Secret.
# A request-phase guardrail rejects any tools/call whose arguments name kind Secret.
GUARDRAILS=''
if [ "$GATEWAY_POLICY" = on ]; then
  GUARDRAILS='      guardrails:
        processors:
          - methods:
              tools/call: Request
            expression:
              condition: >-
                has(mcp.params.arguments) && has(mcp.params.arguments.kind) &&
                string(mcp.params.arguments.kind).matches("(?i)^secrets?$")
              reject: Secrets are not readable through this gateway'
fi
python3 - "$STATE" "$EXPR" "$GUARDRAILS" <<'PY' | kubectl apply -f - >/dev/null
import os, sys
state, expr, guard = sys.argv[1], sys.argv[2], sys.argv[3]
v = dict(line.strip().split("=", 1) for line in open("versions.env") if "=" in line and not line.startswith("#"))
m = open("manifests/g1/gateway.yaml").read()
img = v["AGW_PROXY_IMAGE"]
for k, val in {
    "__AGW_REGISTRY__": img.rsplit("/", 1)[0], "__AGW_REPOSITORY__": img.rsplit("/", 1)[1],
    "__AGW_VERSION__": v["AGW_VERSION"], "__AGW_PROXY_DIGEST__": v["AGW_PROXY_DIGEST"],
    "__JWKS__": open(os.path.join(state, "jwks.json")).read(),
    "__TOOL_EXPR__": expr.replace("'", "''"),
    "__GUARDRAILS__": guard,
}.items():
    m = m.replace(k, val)
print(m)
PY
kubectl -n gw wait --for=condition=Programmed gateway/agent-gateway --timeout=180s
for i in $(seq 1 60); do
  n=$(kubectl -n gw get pods -l gateway.networking.k8s.io/gateway-name=agent-gateway -o jsonpath='{.items[*].status.containerStatuses[*].ready}' 2>/dev/null || true)
  say "gateway pod ready: ${n:-none} ($i)"
  [ "$n" = true ] && break
  sleep 2
done

say "images actually running"
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{range .status.containerStatuses[*]}{.imageID}{" "}{end}{"\n"}{end}' \
  | grep -E '^(mcp|gw|agentgateway-system) ' | tee "$STATE/images.txt"
