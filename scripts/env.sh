# Shared settings for the build scripts. Override any of these in the
# environment.
ARC_ALIVE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHROMIUM_SRC="${CHROMIUM_SRC:-/Volumes/T9/chromium/src}"
DEPOT_TOOLS="${DEPOT_TOOLS:-/Volumes/T9/chromium/depot_tools}"
CHROMIUM_TAG="${CHROMIUM_TAG:-158.0.8127.89}"
OUT_DIR="${OUT_DIR:-out/Release}"
LOG_DIR="${LOG_DIR:-$ARC_ALIVE_ROOT/out/logs}"
# Where scripts/package.sh puts the signed framework and the test host and
# VM tests take it from; a candidate build can go elsewhere until it passes.
DIST_DIR="${DIST_DIR:-$ARC_ALIVE_ROOT/out/dist}"
export PATH="$DEPOT_TOOLS:$ARC_ALIVE_ROOT/.local/bin:$PATH"
