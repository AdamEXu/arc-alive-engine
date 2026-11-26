#!/bin/bash
# Builds, packages, rebuilds the test host and runs the given scenario groups
# (tests/host/run_all.sh, inside the test VM) while holding a lock, so that parallel agents never
# build or run the shared out/ directories at the same time.
# Usage: scripts/locked_cycle.sh [group...]
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
lock="${TMPDIR:-/tmp}/arc-alive-build.lock"
until mkdir "$lock" 2>/dev/null; do sleep 10; done
trap 'rmdir "$lock"' EXIT
mkdir -p "$root/out/logs"
if ! "$root/scripts/build.sh" > "$root/out/logs/locked-build.log" 2>&1; then
  grep -E "error:|FAILED|ld:" "$root/out/logs/locked-build.log" | head -30
  echo "build failed (full log: out/logs/locked-build.log)"
  exit 1
fi
"$root/scripts/package.sh" > /dev/null && "$root/tests/host/build.sh" > /dev/null || exit 1
[[ $# -gt 0 ]] && "$root/scripts/remote_test.sh" tests/host/run_all.sh "$@"
