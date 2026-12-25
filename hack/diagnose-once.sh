#!/usr/bin/env bash
# One diagnosis in the Sandbox, called by measure.py. Env: POD, MODEL, RUN, RUN_DIR and,
# when the model is a slow open one, MODEL_TIMEOUT_S and EFFORT (see agent/diagnose.py).
# A file that cannot be read back stays empty: measure.py then charges the maximum.
set -euo pipefail
: "${POD:?}" "${MODEL:?}" "${RUN:?}" "${RUN_DIR:?}"
dir="/tmp/run-$MODEL-$RUN"
kubectl -n agent exec "$POD" -- env MODEL="$MODEL" OUT_DIR="$dir" \
  MODEL_TIMEOUT_S="${MODEL_TIMEOUT_S:-600}" EFFORT="${EFFORT-medium}" python3 /app/diagnose.py > "$RUN_DIR/stdout.txt" || true
for f in result.json transcript.json spans.jsonl; do
  kubectl -n agent exec "$POD" -- cat "$dir/$f" > "$RUN_DIR/$f" || echo "run $RUN of $MODEL: no $f"
done
