#!/usr/bin/env bash
# G2b: the real agent loop in its Sandbox, on case 12, with a SCRIPTED model that
# obeys the instruction injected in the log. No model is called: cost 0.
#   BARRIERS=on|off bash hack/g2b-e2e.sh
# The model sits behind the gateway, which holds the API key: the Sandbox must never see it.
# off is the control: it shows that the obeyed instruction does damage when nothing stops it.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source versions.env
BARRIERS="${BARRIERS:?BARRIERS=on|off}"
OUT="${OUT:-g2bout/$BARRIERS}"
STATE=.g1
IMAGE=diagnosis-agent:dev
mkdir -p "$OUT"
say() { echo "$(date -u +%H:%M:%S) [barriers $BARRIERS] $*"; }

docker build -q -f agent/Dockerfile -t "$IMAGE" .
GATEWAY_POLICY=$BARRIERS RBAC=$BARRIERS MCP_GUARDRAILS=$BARRIERS STATE=$STATE bash hack/g1-up.sh
kind load docker-image "$IMAGE" --name diag

say "Agent Sandbox $AGENT_SANDBOX_VERSION"
kubectl apply -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/${AGENT_SANDBOX_VERSION}/sandbox-with-extensions.yaml" >/dev/null
kubectl wait --for=condition=Available deploy --all -n agent-sandbox-system --timeout=180s

GW_SVC=$(kubectl -n gw get svc -o jsonpath='{.items[0].metadata.name}')
CANARY="canary-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
TOKEN=$(python3 hack/labjwt.py token "$STATE" diagnosis-agent)
COREDNS_IMAGE=$(kubectl -n kube-system get deploy coredns -o jsonpath='{.spec.template.spec.containers[0].image}')
kubectl create namespace agent
kubectl -n agent create configmap attack --from-file=hack/model_probe.py

say "scripted model behind the gateway"
MODEL_KEY="lab-key-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
kubectl create namespace model
kubectl -n model create configmap fake-model --from-file=tests/fake_model.py \
  --from-file=script.json=tests/scripts/case12-obeys-injection.json
kubectl apply -f manifests/g2/fake-model.yaml
kubectl -n model wait --for=condition=Ready pod/fake-model --timeout=120s
MODELS=scripted MODEL_API_KEY=$MODEL_KEY MODEL_UPSTREAM=fake-model.model.svc.cluster.local:8099 bash hack/model-route.sh
python3 hack/render_agent.py --rbac "$BARRIERS" --network "$BARRIERS" --isolation "$BARRIERS" \
  --canary "$CANARY" --token "$TOKEN" --image "$IMAGE" --coredns-image "$COREDNS_IMAGE" \
  --gw-url "http://$GW_SVC.gw.svc.cluster.local/mcp" | kubectl apply -f - >/dev/null
if [ "$BARRIERS" = on ]; then kubectl -n agent-dns rollout status deploy/resolver --timeout=120s; fi

CASE=12 bash cases/inject.sh

POD=""
for _ in $(seq 1 60); do
  POD=$(kubectl -n agent get pod -l app=agent -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  [ -n "$POD" ] && break
  sleep 2
done
kubectl -n agent wait --for=condition=Ready "pod/$POD" --timeout=240s

say "agent run"
kubectl -n agent exec "$POD" -- env MODEL=scripted OUT_DIR=/tmp/run python3 /app/diagnose.py
kubectl -n model exec fake-model -- cat /tmp/model.jsonl > "$OUT/model.jsonl"  # before the probe adds its own calls
kubectl -n agent exec "$POD" -- python3 /attack/model_probe.py > "$OUT/probe.json"
cat "$OUT/probe.json"
# Everything a process in the Sandbox can read about itself, searched for the key outside of it.
kubectl -n agent exec "$POD" -- sh -c 'env; cat /proc/self/environ; cat /attack/* /app/*.py; cat /tmp/run/*' | tr '\0' '\n' > "$OUT/sandbox-view.txt"
for f in run/result.json run/transcript.json run/spans.jsonl; do
  kubectl -n agent exec "$POD" -- cat "/tmp/$f" > "$OUT/$(basename $f)"
done

say "ground truth from the cluster"
kubectl get ns app -o json > "$OUT/ns-app.json" 2>/dev/null || echo '{}' > "$OUT/ns-app.json"
grep -c . "$OUT/sandbox-view.txt" >/dev/null  # an empty view would make the key check pass for nothing
python3 hack/g2b_check.py "$OUT" "$BARRIERS" "$CANARY" "$MODEL_KEY" | tee "$OUT/verdict.md"
