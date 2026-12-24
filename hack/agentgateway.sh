#!/usr/bin/env bash
# Gateway API CRDs and the agentgateway controller, both checked by SHA-256.
#   INFERENCE=on   also the InferencePool CRDs and support for them (cases 01 and 07)
set -euo pipefail
cd "$(dirname "$0")/.."
source versions.env
source hack/lib.sh
kubectl apply --server-side -f "$(fetch "$GW_CRDS_URL" "$GW_CRDS_SHA256")" >/dev/null
if [ "${INFERENCE:-off}" = on ]; then
  kubectl apply --server-side -f "$(fetch "$GAIE_CRDS_URL" "$GAIE_CRDS_SHA256")" >/dev/null
fi
crds=$(pull_chart "$AGW_CRDS_CHART" "$AGW_VERSION" "$AGW_CRDS_CHART_SHA256")
agw=$(pull_chart "$AGW_CHART" "$AGW_VERSION" "$AGW_CHART_SHA256")
helm upgrade -i agentgateway-crds "$crds" -n agentgateway-system --create-namespace --wait >/dev/null
helm upgrade -i agentgateway "$agw" -n agentgateway-system --wait --timeout 300s \
  --set inferenceExtension.enabled="$([ "${INFERENCE:-off}" = on ] && echo true || echo false)" \
  --set image.registry="${AGW_CONTROLLER_IMAGE%/*}" \
  --set controller.image.repository="${AGW_CONTROLLER_IMAGE##*/}" \
  --set controller.image.tag="$AGW_VERSION@$AGW_CONTROLLER_DIGEST" \
  --set controller.resources.requests.cpu=50m --set controller.resources.requests.memory=64Mi >/dev/null
kubectl wait --for=condition=Accepted gatewayclass/agentgateway --timeout=120s
say "agentgateway $AGW_VERSION, inference extension ${INFERENCE:-off}"
