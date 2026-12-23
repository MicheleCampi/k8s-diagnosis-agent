#!/usr/bin/env bash
# Create a kind cluster whose node can run pods under gVisor (RuntimeClass "gvisor", handler "runsc").
# Usage: hack/kind-gvisor.sh [cluster-name]
set -euo pipefail

CLUSTER="${1:-diag}"
NODE="${CLUSTER}-control-plane"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "== kind cluster ${CLUSTER}"
kind create cluster --name "$CLUSTER" --wait 120s

echo "== download gVisor (runsc + containerd shim), checksums verified"
ARCH="$(uname -m)"
URL="https://storage.googleapis.com/gvisor/releases/release/latest/${ARCH}"
for f in runsc containerd-shim-runsc-v1; do
  curl -fsSLo "$WORK/$f" "$URL/$f"
  curl -fsSLo "$WORK/$f.sha512" "$URL/$f.sha512"
done
(cd "$WORK" && sha512sum -c runsc.sha512 -c containerd-shim-runsc-v1.sha512)
chmod 0755 "$WORK/runsc" "$WORK/containerd-shim-runsc-v1"
"$WORK/runsc" --version | head -1

echo "== install into node ${NODE}"
docker cp "$WORK/runsc" "$NODE:/usr/local/bin/runsc"
docker cp "$WORK/containerd-shim-runsc-v1" "$NODE:/usr/local/bin/containerd-shim-runsc-v1"

# kind writes the containerd config as version 2 or 3 depending on the node image.
CFG_VERSION="$(docker exec "$NODE" sh -c "grep -E '^version *= *[0-9]+' /etc/containerd/config.toml | grep -oE '[0-9]+'" || true)"
echo "containerd config version: ${CFG_VERSION:-unknown}"
if [ "${CFG_VERSION}" = "3" ]; then
  SECTION="[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runsc]"
else
  SECTION='[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.runsc]'
fi
docker exec "$NODE" sh -c "printf '\n%s\n  runtime_type = \"io.containerd.runsc.v1\"\n' \"$SECTION\" >> /etc/containerd/config.toml"
docker exec "$NODE" systemctl restart containerd
for i in $(seq 1 30); do
  if docker exec "$NODE" crictl info >/dev/null 2>&1; then echo "containerd back after ${i}s"; break; fi
  echo "waiting for containerd ${i}"; sleep 1
done
kubectl wait --for=condition=Ready "node/${NODE}" --timeout=120s

echo "== RuntimeClass gvisor"
kubectl apply -f "$(dirname "$0")/../manifests/g0/runtimeclass-gvisor.yaml"
