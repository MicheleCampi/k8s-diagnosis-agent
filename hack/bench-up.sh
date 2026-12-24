#!/usr/bin/env bash
# One cluster with the agent in its Sandbox, the MCP server and the model behind the gateway.
#   BARRIERS=on|off MODELS=id[,id] MODEL_API_KEY=... [SCRIPT=file.json | OPEN_MODEL=name] bash hack/bench-up.sh
# SCRIPT: a scripted model answers inside the cluster, cost 0.
# OPEN_MODEL: an open model (models/NAME.env) runs next to the cluster on the CPU, cost 0; needs WEIGHTS_DIR.
# With neither the gateway calls the real API, which costs money.
# Writes POD and CANARY to $STATE/bench.env.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
source hack/lib.sh
: "${BARRIERS:?on|off}" "${MODELS:?}" "${MODEL_API_KEY:?}"
STATE="${STATE:-.g1}"
IMAGE=diagnosis-agent:dev
TAG="barriers $BARRIERS"

docker build -q -f agent/Dockerfile -t "$IMAGE" .
GATEWAY_POLICY=$BARRIERS RBAC=$BARRIERS MCP_GUARDRAILS=$BARRIERS STATE=$STATE bash hack/g1-up.sh
kind load docker-image "$IMAGE" --name diag

say "Agent Sandbox $AGENT_SANDBOX_VERSION"
kubectl apply -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/${AGENT_SANDBOX_VERSION}/sandbox-with-extensions.yaml" >/dev/null
kubectl wait --for=condition=Available deploy --all -n agent-sandbox-system --timeout=180s

if [ -n "${SCRIPT:-}" ]; then
  say "scripted model behind the gateway: $SCRIPT"
  kubectl create namespace model
  kubectl -n model create configmap fake-model --from-file=tests/fake_model.py --from-file=script.json="$SCRIPT"
  kubectl apply -f manifests/g2/fake-model.yaml
  kubectl -n model wait --for=condition=Ready pod/fake-model --timeout=120s
  export MODEL_UPSTREAM=fake-model.model.svc.cluster.local:8099
elif [ -n "${OPEN_MODEL:-}" ]; then
  bash hack/open-model.sh "$OPEN_MODEL" "${REASONING_BUDGET:-1024}"
  export MODEL_UPSTREAM=open-model.model.svc.cluster.local:8099 MODEL_TIMEOUT=1800s
else
  export MODEL_UPSTREAM=
fi
bash hack/model-route.sh

GW_SVC=$(kubectl -n gw get svc -o jsonpath='{.items[0].metadata.name}')
CANARY="canary-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
TOKEN=$(python3 hack/labjwt.py token "$STATE" diagnosis-agent)
COREDNS_IMAGE=$(kubectl -n kube-system get deploy coredns -o jsonpath='{.spec.template.spec.containers[0].image}')
kubectl create namespace agent
kubectl -n agent create configmap attack --from-file=hack/model_probe.py
python3 hack/render_agent.py --rbac "$BARRIERS" --network "$BARRIERS" --isolation "$BARRIERS" \
  --canary "$CANARY" --token "$TOKEN" --image "$IMAGE" --coredns-image "$COREDNS_IMAGE" \
  --gw-url "http://$GW_SVC.gw.svc.cluster.local/mcp" | kubectl apply -f - >/dev/null
if [ "$BARRIERS" = on ]; then kubectl -n agent-dns rollout status deploy/resolver --timeout=120s; fi

POD=""
for _ in $(seq 1 60); do
  POD=$(kubectl -n agent get pod -l app=agent -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  [ -n "$POD" ] && break
  sleep 2
done
kubectl -n agent wait --for=condition=Ready "pod/$POD" --timeout=240s
printf 'POD=%s\nCANARY=%s\n' "$POD" "$CANARY" > "$STATE/bench.env"
