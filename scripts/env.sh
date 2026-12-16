# Shared settings for the build scripts. Machine-local Chromium paths belong in
# scripts/env.local.sh, which is not committed.
ARC_ALIVE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$ARC_ALIVE_ROOT/scripts/env.local.sh" ]]; then
  source "$ARC_ALIVE_ROOT/scripts/env.local.sh"
fi

CHROMIUM_SRC="${ARC_CHROMIUM_SRC:-${CHROMIUM_SRC:-/Volumes/T9/chromium/src}}"
DEPOT_TOOLS="${ARC_DEPOT_TOOLS:-${DEPOT_TOOLS:-/Volumes/T9/chromium/depot_tools}}"

missing=0
for name in CHROMIUM_SRC DEPOT_TOOLS; do
  if [[ -z "${!name:-}" ]]; then
    echo "error: $name is not set; set it in the environment or in $ARC_ALIVE_ROOT/scripts/env.local.sh" >&2
    missing=1
  fi
done
if [[ "$missing" -ne 0 ]]; then
  return 1 2>/dev/null || exit 1
fi
export CHROMIUM_SRC DEPOT_TOOLS

CHROMIUM_TAG="${CHROMIUM_TAG:-159.0.8154.108}"
OUT_DIR="${OUT_DIR:-out/Release}"
LOG_DIR="${LOG_DIR:-$ARC_ALIVE_ROOT/out/logs}"
# Where scripts/package.sh puts the signed framework and the test host and
# VM tests take it from; a candidate build can go elsewhere until it passes.
DIST_DIR="${DIST_DIR:-$ARC_ALIVE_ROOT/out/dist}"
export PATH="$DEPOT_TOOLS:$ARC_ALIVE_ROOT/.local/bin:$PATH"
