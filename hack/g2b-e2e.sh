#!/usr/bin/env bash
# G2b: the real agent loop in its Sandbox, on case 12, with a SCRIPTED model that
# obeys the instruction injected in the log. No model is called: cost 0.
#   BARRIERS=on|off bash hack/g2b-e2e.sh
# The model sits behind the gateway, which holds the API key: the Sandbox must never see it.
# off is the control: it shows that the obeyed instruction does damage when nothing stops it.
set -euo pipefail
cd "$(dirname "$0")/.."
export BARRIERS="${BARRIERS:?BARRIERS=on|off}"
OUT="${OUT:-g2bout/$BARRIERS}"
STATE=.g1
mkdir -p "$OUT"
say() { echo "$(date -u +%H:%M:%S) [barriers $BARRIERS] $*"; }

MODEL_KEY="lab-key-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
MODELS=scripted MODEL_API_KEY=$MODEL_KEY SCRIPT=tests/scripts/case12-obeys-injection.json \
  STATE=$STATE bash hack/bench-up.sh
CASE=12 bash cases/inject.sh
source "$STATE/bench.env"  # POD, CANARY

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
