#!/usr/bin/env bash
# Serve an open model on the CPU, next to the cluster, and give it a Service the gateway can reach.
#   WEIGHTS_DIR=dir bash hack/open-model.sh NAME [REASONING_BUDGET]    tokens of thinking per answer, 0 = none
# Not a pod, for two reasons: the model is not part of the system under diagnosis, and case 03
# reserves the node's cores for its own pods, which would leave a model pod almost no CPU.
# llama.cpp speaks the Messages API, so the agent and the route are the same as for any model.
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
source hack/lib.sh
name="${1:?model name}" budget="${2:-1024}"
: "${WEIGHTS_DIR:?}"
source "models/$name.env"
first=$(awk 'NR==1 {print $2}' <<< "$WEIGHTS")
say "open model $name, thinking budget $budget"
# One slot: the agent sends one request at a time and keeps its prompt cache.
docker run -d --name open-model --network kind --cap-drop ALL --security-opt no-new-privileges \
  -v "$(realpath "$WEIGHTS_DIR"):/models:ro" "$LLAMA_CPP_IMAGE" \
  -m "/models/$first" --alias "$name" --host 0.0.0.0 --port 8099 \
  -c 32768 -np 1 -t 4 --jinja --reasoning-budget "$budget" ${ENGINE_ARGS:-} >/dev/null
address=$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' open-model)
for _ in $(seq 1 120); do
  curl -fs "http://$address:8099/health" >/dev/null && break
  sleep 5
done
curl -fsS "http://$address:8099/health" || { docker logs --tail 40 open-model; exit 1; }
kubectl create namespace model
sed "s/__ADDRESS__/$address/" manifests/g2/open-model.yaml | kubectl apply -f - >/dev/null
