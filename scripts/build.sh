#!/bin/bash
# Configures and builds ArcCore.framework. Usage: scripts/build.sh [--background]
# ARC_ARGS selects the args file (default build/args.gn), OUT_DIR the output,
# JOBS the ninja parallelism (default: autoninja's choice).
# With --background the build runs under nohup and logs to out/logs/build.log.
set -euo pipefail
source "$(dirname "$0")/env.sh"

"$ARC_ALIVE_ROOT/scripts/setup_chromium.sh"
cd "$CHROMIUM_SRC"
mkdir -p "$OUT_DIR" "$LOG_DIR"
cp "${ARC_ARGS:-$ARC_ALIVE_ROOT/build/args.gn}" "$OUT_DIR/args.gn"
gn gen "$OUT_DIR"

targets=(chrome:chrome_framework)
[[ -n "${JOBS:-}" ]] && targets=(-j "$JOBS" "${targets[@]}")
if [[ "${1:-}" == "--background" ]]; then
  nohup autoninja -C "$OUT_DIR" "${targets[@]}" > "$LOG_DIR/build.log" 2>&1 &
  echo "building in background (pid $!), log: $LOG_DIR/build.log"
else
  autoninja -C "$OUT_DIR" "${targets[@]}"
fi
