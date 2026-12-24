#!/usr/bin/env bash
# Serve an open model inside the cluster. The weights are already on the node (WEIGHTS_DIR of kind-gvisor.sh).
#   bash hack/open-model.sh NAME [REASONING_BUDGET]    tokens of thinking per answer, 0 = none
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
source hack/lib.sh
name="${1:?model name}" budget="${2:-1024}"
source "models/$name.env"
first=$(awk 'NR==1 {print $2}' <<< "$WEIGHTS")
say "open model $name, thinking budget $budget"
kubectl create namespace model
# One slot: the agent sends one request at a time and keeps its prompt cache.
python3 - "$LLAMA_CPP_IMAGE" -m "/models/$first" --alias "$name" --host 0.0.0.0 --port 8099 \
  -c 32768 -np 1 -t 4 --jinja --reasoning-budget "$budget" ${ENGINE_ARGS:-} <<'PY' | kubectl apply -f - >/dev/null
import json, sys
m = open("manifests/g2/open-model.yaml").read()
print(m.replace("__IMAGE__", sys.argv[1]).replace("__ARGS__", json.dumps(sys.argv[2:])))
PY
kubectl -n model wait --for=condition=Ready pod/open-model --timeout=600s || {
  kubectl -n model describe pod open-model | tail -20; kubectl -n model logs open-model --tail=40; exit 1; }
