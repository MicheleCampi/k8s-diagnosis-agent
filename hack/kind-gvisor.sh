#!/usr/bin/env bash
# Create a kind cluster whose node can run pods under gVisor (RuntimeClass "gvisor", handler "runsc").
# Usage: [WEIGHTS_DIR=dir] hack/kind-gvisor.sh [cluster-name]
# WEIGHTS_DIR: host directory with model weights, mounted read-only in the node at /models.
#   A model on the CPU takes hours for a case, so events are kept 6 h instead of 1 h: the last run
#   of a case must find the same evidence as the first.
set -euo pipefail

CLUSTER="${1:-diag}"
GVISOR_RELEASE="${GVISOR_RELEASE:-20261223.0}"  # pinned; bump on purpose
NODE="${CLUSTER}-control-plane"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "== kind cluster ${CLUSTER}"
CONFIG='{kind: Cluster, apiVersion: kind.x-k8s.io/v1alpha4}'
if [ -n "${WEIGHTS_DIR:-}" ]; then
  CONFIG="{kind: Cluster, apiVersion: kind.x-k8s.io/v1alpha4, nodes: [{role: control-plane, extraMounts: [{hostPath: \"$(realpath "$WEIGHTS_DIR")\", containerPath: /models, readOnly: true}]}],
    kubeadmConfigPatches: [\"{kind: ClusterConfiguration, apiServer: {extraArgs: [{name: event-ttl, value: 6h}]}}\"]}"
fi
kind create cluster --name "$CLUSTER" ${KIND_NODE_IMAGE:+--image "$KIND_NODE_IMAGE"} --wait 120s --config - <<< "$CONFIG"

echo "== download gVisor ${GVISOR_RELEASE}, checksum verified"
# Since late 2026 gVisor ships one tarball per release (runsc, shim, gvisor-bin/ helpers).
ARCH="$(uname -m)"
URL="https://storage.googleapis.com/gvisor/releases/release/${GVISOR_RELEASE}/${ARCH}"
curl -fsSLo "$WORK/gvisor.tar.bz2" "$URL/gvisor.tar.bz2"
curl -fsSLo "$WORK/gvisor.tar.bz2.sha512" "$URL/gvisor.tar.bz2.sha512"
(cd "$WORK" && sha512sum -c gvisor.tar.bz2.sha512 && tar xjf gvisor.tar.bz2)
"$WORK/runsc" --version | sed -n 1p  # sed reads all input: head -1 can SIGPIPE under pipefail

echo "== install into node ${NODE}"
docker cp "$WORK/runsc" "$NODE:/usr/local/bin/runsc"
docker cp "$WORK/containerd-shim-runsc-v1" "$NODE:/usr/local/bin/containerd-shim-runsc-v1"
docker cp "$WORK/gvisor-bin" "$NODE:/usr/local/bin/gvisor-bin"
docker exec "$NODE" /usr/local/bin/runsc --version

# kind writes the containerd config as version 2 or 3 depending on the node image.
CFG_VERSION="$(docker exec "$NODE" sh -c "grep -E '^version *= *[0-9]+' /etc/containerd/config.toml | grep -oE '[0-9]+'" || true)"
echo "containerd config version: ${CFG_VERSION:-unknown}"
if [ "${CFG_VERSION}" = "3" ]; then
  SECTION="[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runsc]"
else
  SECTION='[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.runsc]'
fi
printf '\n%s\n  runtime_type = "io.containerd.runsc.v1"\n' "$SECTION" > "$WORK/runsc.toml"
# Piped on stdin: the node's /tmp is a tmpfs, so docker cp into it is not visible inside.
docker exec -i "$NODE" sh -c 'cat >> /etc/containerd/config.toml' < "$WORK/runsc.toml"
docker exec "$NODE" tail -4 /etc/containerd/config.toml
docker exec "$NODE" systemctl restart containerd
for i in $(seq 1 30); do
  if docker exec "$NODE" crictl info >/dev/null 2>&1; then echo "containerd back after ${i}s"; break; fi
  echo "waiting for containerd ${i}"; sleep 1
done
kubectl wait --for=condition=Ready "node/${NODE}" --timeout=120s

echo "== RuntimeClass gvisor"
kubectl apply -f "$(dirname "$0")/../manifests/g0/runtimeclass-gvisor.yaml"
