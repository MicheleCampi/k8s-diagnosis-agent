#!/usr/bin/env bash
# Download the weights of an open model, refused if a SHA-256 is not the pin.
#   bash hack/fetch-weights.sh NAME DIR      NAME: a file models/NAME.env
set -euo pipefail
cd "$(dirname "$0")/.."
source "models/${1:?model name}.env"
dir="${2:?directory}"
mkdir -p "$dir"
while read -r sha file; do
  [ -f "$dir/$file" ] || curl -fsSL --retry 5 --retry-all-errors -C - -o "$dir/$file" "$WEIGHTS_BASE/$file"
  echo "$sha  $dir/$file" | sha256sum -c -
done <<< "$WEIGHTS"
