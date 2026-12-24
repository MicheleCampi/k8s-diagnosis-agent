# Helpers shared by the harness scripts (sourced, from the repository root, after versions.env).
CHARTS="${CHARTS:-.charts}"
say() { echo "$(date -u +%H:%M:%S) ${TAG:+[$TAG] }$*"; }
pull_chart() {  # OCI VERSION SHA256 -> local path, refused if the SHA-256 is not the pin
  local f; f="$CHARTS/$(basename "$1")-$2.tgz"; mkdir -p "$CHARTS"
  [ -f "$f" ] || helm pull "$1" --version "$2" -d "$CHARTS" >/dev/null
  echo "$3  $f" | sha256sum -c --quiet - >&2 && echo "$f"
}
fetch() {  # URL SHA256 -> local path, refused if the SHA-256 is not the pin
  local f; f="$CHARTS/$(echo "$2" | cut -c1-12)-$(basename "$1")"; mkdir -p "$CHARTS"
  [ -f "$f" ] || curl -fsSL --retry 3 -o "$f" "$1"
  echo "$2  $f" | sha256sum -c --quiet - >&2 && echo "$f"
}
