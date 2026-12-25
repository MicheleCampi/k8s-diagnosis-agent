#!/usr/bin/env bash
# Put a model behind the gateway.
#   MODELS=id[,id...] MODEL_API_KEY=... [MODEL_UPSTREAM=host:port] [MODEL_TIMEOUT=300s] bash hack/model-route.sh
# Without MODEL_UPSTREAM the gateway calls the real Anthropic API over TLS, which costs money.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${MODELS:?}" "${MODEL_API_KEY:?}"
# The key goes through stdin: never in an argument list, never in a log.
printf '%s' "$MODEL_API_KEY" | kubectl -n gw create secret generic model-key \
  --from-file=Authorization=/dev/stdin --dry-run=client -o yaml | kubectl apply -f - >/dev/null
python3 - "$MODELS" "${MODEL_UPSTREAM:-}" "${MODEL_TIMEOUT:-300s}" <<'PY' | kubectl apply -f - >/dev/null
import sys
models, upstream = sys.argv[1].split(","), sys.argv[2]
host = "      host: {}\n      port: {}".format(*upstream.rsplit(":", 1)) if upstream else ""
m = open("manifests/g2/model-route.yaml").read()
print(m.replace("__UPSTREAM__", host).replace("__TIMEOUT__", sys.argv[3]).replace("__MODELS__", ", ".join(f'"{x}"' for x in models)))
PY
kubectl -n gw wait --for=condition=Accepted agentgatewaybackend/model --timeout=60s
