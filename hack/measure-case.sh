#!/usr/bin/env bash
# One case, every planned diagnosis, inside a budget. Every barrier is on.
#   CASE=01..12 MODELS=id[,id] RUNS=3 BUDGET_USD=0.75 MODEL_API_KEY=... bash hack/measure-case.sh
#   CASE=01..12 REHEARSAL=on bash hack/measure-case.sh     scripted model, cost 0: checks that the
#       agent can read the evidence of the case and that the whole path works
#   CASE=01..12 OPEN_MODEL=name WEIGHTS_DIR=dir RUNS=3 bash hack/measure-case.sh    open model on the CPU, cost 0;
#       RUNS=0 only checks that model and case fit on the machine together
set -euo pipefail
cd "$(dirname "$0")/.."
source hack/lib.sh
: "${CASE:?01..12}"
TAG="measure $CASE"
export STATE=.g1 BARRIERS=on
OUT="g3out/$CASE"
if [ "${REHEARSAL:-off}" = on ]; then
  export MODELS=scripted MODEL_API_KEY=lab-key SCRIPT=tests/scripts/reads-and-submits.json
  RUNS=2 BUDGET_USD=0.75
fi
if [ -n "${OPEN_MODEL:-}" ]; then
  : "${WEIGHTS_DIR:?}"
  export MODELS=$OPEN_MODEL MODEL_API_KEY=lab-key BUDGET_USD=0 EFFORT= MODEL_TIMEOUT_S=1800 TOKEN_TTL_S=21600 EVENT_TTL=6h
fi
: "${MODELS:?}" "${RUNS:?}" "${BUDGET_USD:?}" "${MODEL_API_KEY:?}"
mkdir -p "$OUT"
bash hack/bench-up.sh
bash cases/inject.sh
source "$STATE/bench.env"
export POD
if [ "${REHEARSAL:-off}" = on ]; then
  say "is the evidence readable by the agent?"
  kubectl -n agent exec -i "$POD" -- python3 - "$CASE" < hack/evidence_probe.py | tee "$OUT/evidence.jsonl"
fi
say "no-model baseline on the same cluster (H7)"
python3 hack/baseline.py --namespaces app > "$OUT/baseline.json"
if [ -n "${OPEN_MODEL:-}" ]; then
  say "speed of $OPEN_MODEL next to the running case, on a fixed text"
  python3 hack/model_speed.py | tee "$OUT/speed.json"
  kubectl -n kube-system get pod -l component=kube-apiserver -o yaml | grep -- --event-ttl
fi
say "diagnoses: $MODELS, $RUNS runs each, at most $BUDGET_USD USD"
python3 hack/measure.py --budget-usd "$BUDGET_USD" --runs "$RUNS" --models "$MODELS" --out "$OUT" -- bash hack/diagnose-once.sh | tee "$OUT/ledger.md"
