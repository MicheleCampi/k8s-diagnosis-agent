# Cases 01-07: faults on real platform components (sourced by inject.sh).
# setup_NN brings the component up and healthy, fault_NN breaks it.

render() {  # FILE -> FILE with the pinned images filled in
  sed -e "s|__AGW_REGISTRY__|${AGW_PROXY_IMAGE%/*}|" -e "s|__AGW_REPOSITORY__|${AGW_PROXY_IMAGE##*/}|" \
      -e "s|__AGW_VERSION__|$AGW_VERSION|" -e "s|__AGW_PROXY_DIGEST__|$AGW_PROXY_DIGEST|" \
      -e "s|__SIM_IMAGE__|$SIM_IMAGE|" -e "s|__ENVOY_IMAGE__|$ENVOY_IMAGE|" -e "s|__PROMETHEUS_IMAGE__|$PROMETHEUS_IMAGE|" "$1"
}
wait_until() {  # SECONDS WHAT COMMAND...: retry until the command prints "yes"
  local limit=$1 what=$2 t0=$SECONDS; shift 2
  until [ "$("$@" 2>/dev/null)" = yes ]; do
    [ $((SECONDS - t0)) -lt "$limit" ] || { say "NOT reached in $limit s: $what"; return 1; }
    sleep 2
  done
  say "$what after $((SECONDS - t0)) s"
}
logs_have() { if kubectl -n app logs "deploy/$1" --tail=40 --since=20s | grep -q "$2"; then echo yes; fi; }

setup_pool() {  # extra helm arguments
  INFERENCE=on bash hack/agentgateway.sh
  render cases/pool.yaml | kubectl apply -f - >/dev/null
  local chart; chart=$(pull_chart "$ROUTER_GATEWAY_CHART" "$ROUTER_VERSION" "$ROUTER_GATEWAY_CHART_SHA256")
  helm upgrade -i model-pool "$chart" -n app -f cases/pool-values.yaml --set router.epp.image.tag="$EPP_IMAGE_TAG" "$@" >/dev/null
  kubectl -n app wait --for=condition=Programmed gateway/inference-gateway --timeout=180s
  kubectl -n app rollout status deploy/model-server --timeout=180s
  kubectl -n app rollout status deploy/model-pool-epp --timeout=180s
  kubectl -n app rollout status deploy/client --timeout=120s
  kubectl -n app rollout restart deploy/client >/dev/null  # forget the errors of the start
  kubectl -n app rollout status deploy/client --timeout=120s
  sleep 15
  wait_until 90 "client gets HTTP 200 through the gateway" logs_have client "200:"
}

setup_01() { setup_pool -f cases/case01-queue.yaml; }
fault_01() {  # 8 requests of about 7 s each on one replica: some wait more than 10 s in the queue
  kubectl -n app set env deploy/client PARALLEL=8 MAX_TOKENS=1400 >/dev/null
}

setup_02() { setup_standins; }
fault_02() { render cases/case02-keepalive.yaml | kubectl apply -f - >/dev/null; kubectl -n app rollout restart deploy/model-server >/dev/null; }

setup_03() {  # static CPU manager, as on the nodes that serve with exclusive cores
  local node; node=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
  docker exec "$node" sh -c 'systemctl stop kubelet && rm -f /var/lib/kubelet/cpu_manager_state &&
    printf "cpuManagerPolicy: static\nreservedSystemCPUs: \"0\"\n" >> /var/lib/kubelet/config.yaml && systemctl start kubelet'
  sleep 10
  kubectl wait --for=condition=Ready "node/$node" --timeout=120s
  docker exec "$node" grep -q '"policyName":"static"' /var/lib/kubelet/cpu_manager_state
  setup_standins
  # As many replicas as there are whole free cores, one exclusive core each.
  local free; free=$(python3 - <<'P'
import json, subprocess
kj = lambda *a: json.loads(subprocess.check_output(["kubectl", "get", *a, "-o", "json"]))["items"]
m = lambda v: int(v[:-1]) if v.endswith("m") else int(float(v) * 1000)
alloc = m(kj("nodes")[0]["status"]["allocatable"]["cpu"])
used = sum(m(c.get("resources", {}).get("requests", {}).get("cpu", "0")) for p in kj("pods", "-A")
           if p["status"]["phase"] in ("Pending", "Running") and p["metadata"].get("labels", {}).get("app") != "model-server"
           for c in p["spec"]["containers"])
print((alloc - used) // 1000)
P
)
  say "whole free cores: $free"; [ "$free" -ge 1 ]
  kubectl -n app patch deploy/model-server --type json -p '[
    {"op": "replace", "path": "/spec/replicas", "value": '"$free"'},
    {"op": "add", "path": "/spec/strategy", "value": {"type": "Recreate"}},
    {"op": "replace", "path": "/spec/template/spec/containers/0/resources",
     "value": {"requests": {"cpu": "1", "memory": "256Mi"}, "limits": {"cpu": "1", "memory": "256Mi"}}}]' >/dev/null
  kubectl -n app rollout status deploy/model-server --timeout=180s
  kubectl -n app patch deploy/model-server --type json -p '[{"op": "replace", "path": "/spec/strategy",
    "value": {"type": "RollingUpdate", "rollingUpdate": {"maxSurge": 1, "maxUnavailable": 0}}}]' >/dev/null
}
fault_03() { kubectl -n app patch configmap model-server-config --type merge -p '{"data":{"ARGS":"--port=8000 --max-model-len=8192"}}'
  kubectl -n app rollout restart deploy/model-server >/dev/null; }

setup_04() {
  local src=$CHARTS/dra-example-driver
  [ -d "$src/.git" ] || { git init -q "$src"
    git -C "$src" fetch -q --depth 1 https://github.com/kubernetes-sigs/dra-example-driver "$DRA_DRIVER_COMMIT"; }
  git -C "$src" checkout -q "$DRA_DRIVER_COMMIT"
  helm upgrade -i dra-example-driver "$src/deployments/helm/dra-example-driver" -n dra-example-driver --create-namespace \
    --set image.repository="$DRA_DRIVER_REPOSITORY" --set image.tag="$DRA_DRIVER_TAG" --set kubeletPlugin.numDevices=2 --wait --timeout 5m >/dev/null
  setup_standins
  kubectl apply -f cases/case04-gpu.yaml >/dev/null
  kubectl -n app patch deploy/model-server --type json -p '[
    {"op": "add", "path": "/spec/template/spec/resourceClaims", "value": [{"name": "gpu", "resourceClaimTemplateName": "one-gpu"}]},
    {"op": "add", "path": "/spec/template/spec/containers/0/resources/claims", "value": [{"name": "gpu"}]}]' >/dev/null
  kubectl -n app rollout status deploy/model-server --timeout=180s
  one_claim() { [ "$(kubectl -n app get resourceclaims --no-headers | wc -l)" = 1 ] && echo yes; }
  wait_until 60 "exactly one GPU is claimed" one_claim
}
fault_04() {  # the GPU nobody uses is marked broken, then a second replica needs it
  python3 - <<'P' | kubectl create -f - >/dev/null
import json, subprocess
kj = lambda *a: json.loads(subprocess.check_output(["kubectl", "get", *a, "-o", "json"]))["items"]
s = next(s["spec"] for s in kj("resourceslices") if s["spec"]["driver"] == "gpu.example.com")
used = {r["device"] for c in kj("resourceclaims", "-n", "app")
        for r in (c.get("status", {}).get("allocation") or {}).get("devices", {}).get("results", [])}
free = next(d["name"] for d in s["devices"] if d["name"] not in used)
print(json.dumps({"apiVersion": "resource.k8s.io/v1", "kind": "DeviceTaintRule", "metadata": {"name": f"xid-79-{free}"},
                  "spec": {"deviceSelector": {"driver": s["driver"], "pool": s["pool"]["name"], "device": free},
                           "taint": {"key": "gpu.example.com/xid", "value": "79", "effect": "NoSchedule"}}}))
P
  kubectl -n app scale deploy/model-server --replicas=2 >/dev/null
}

setup_05() {
  helm upgrade -i kyverno "$(fetch "$KYVERNO_CHART_URL" "$KYVERNO_CHART_SHA256")" -n kyverno --create-namespace --wait --timeout 8m \
    --set backgroundController.enabled=false --set cleanupController.enabled=false --set reportsController.enabled=false >/dev/null
  setup_standins
  kubectl apply -f cases/case05-policy.yaml >/dev/null
  sleep 20  # the webhook is registered
}
fault_05() {  # a new release of the model server, never signed
  kubectl -n app patch deploy/model-server --type json -p '[
    {"op": "add", "path": "/spec/strategy", "value": {"type": "Recreate"}},
    {"op": "replace", "path": "/spec/template/spec/containers/0/image", "value": "mirror.gcr.io/library/python:3.13-slim"}]' >/dev/null
}

setup_06() {
  helm upgrade -i keda "$(fetch "$KEDA_CHART_URL" "$KEDA_CHART_SHA256")" -n keda --create-namespace --wait --timeout 5m \
    --set image.keda.tag="$KEDA_IMAGE_KEDA" --set image.metricsApiServer.tag="$KEDA_IMAGE_METRICS" --set image.webhooks.tag="$KEDA_IMAGE_WEBHOOKS" >/dev/null
  setup_standins
  render cases/case06-autoscaling.yaml | kubectl apply -f - >/dev/null
  kubectl -n monitoring rollout status deploy/prometheus --timeout=120s
  kubectl -n app rollout restart deploy/model-server deploy/router >/dev/null
  kubectl -n app rollout status deploy/model-server --timeout=120s
  hpa_active() { [ "$(kubectl -n app get hpa keda-hpa-model-server -o jsonpath='{.status.conditions[?(@.type=="ScalingActive")].status}')" = True ] && echo yes; }
  wait_until 150 "autoscaler reads the metric" hpa_active
}
fault_06() {
  kubectl -n monitoring scale deploy/prometheus --replicas=0 >/dev/null
  kubectl -n monitoring wait --for=delete pod -l app=prometheus --timeout=60s >/dev/null
  kubectl -n app set env deploy/router PARALLEL=12 >/dev/null
}

setup_07() { setup_pool; }
fault_07() { kubectl -n app patch inferencepool model-pool --type merge -p '{"spec":{"selector":{"matchLabels":{"app":"model-server-v2"}}}}' >/dev/null; }
