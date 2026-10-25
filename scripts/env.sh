# Shared settings for the build scripts. Override any of these in the
# environment.
ARC_ALIVE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHROMIUM_SRC="${CHROMIUM_SRC:-/Volumes/T9/chromium/src}"
DEPOT_TOOLS="${DEPOT_TOOLS:-/Volumes/T9/chromium/depot_tools}"
CHROMIUM_TAG="${CHROMIUM_TAG:-156.0.8078.48}"
OUT_DIR="${OUT_DIR:-out/Release}"
LOG_DIR="${LOG_DIR:-$ARC_ALIVE_ROOT/out/logs}"
export PATH="$DEPOT_TOOLS:$PATH"
