#!/bin/bash
# Runs a windowed test command inside the test VM (alive-lab) instead of on
# this Mac: copies the built test host, out/dist and the test sources to the
# VM, runs the command there from the same relative layout, and copies the
# results back. Builds stay on the Mac.
# Usage: scripts/remote_test.sh <command relative to the repo root> [args...]
#   scripts/remote_test.sh tests/host/run_all.sh web_contents browser
#   scripts/remote_test.sh tests/large_profile/run.sh
#   WRONG_KEY=1 scripts/remote_test.sh tests/stock_profile/run.sh
# Environment: ARC_TEST_VM (ssh host, default alive-lab), ARC_TEST_VM_ROOT
# (default /Volumes/Work/arc-alive), DIST_DIR (the framework to test, default
# out/dist; it is out/dist inside the VM); WRONG_KEY, KEYCHAIN, SCENARIOS,
# HOST_TIMEOUT and LP_* are passed through.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
vm="${ARC_TEST_VM:-alive-lab}"
remote="${ARC_TEST_VM_ROOT:-/Volumes/Work/arc-alive}"
ssh_opts=(-F "$root/.local/vm/ssh_config")
rsync_ssh="ssh -F $root/.local/vm/ssh_config"

[[ $# -gt 0 ]] || { echo "usage: $0 <command> [args...]" >&2; exit 2; }

ssh "${ssh_opts[@]}" "$vm" "mkdir -p '$remote/out' '$remote/engine'" || exit 1
rsync -a --delete -e "$rsync_ssh" \
  --exclude 'results/' --exclude '__pycache__/' \
  "$root/tests" "$root/tools" "$root/scripts" "$root/build" "$vm:$remote/" || exit 1
rsync -a --delete -e "$rsync_ssh" "$root/engine/api" "$vm:$remote/engine/" || exit 1
rsync -a --delete -e "$rsync_ssh" "${DIST_DIR:-$root/out/dist}/" "$vm:$remote/out/dist/" || exit 1
rsync -a --delete -e "$rsync_ssh" \
  "$root/out/host/ArcAliveTestHost.app" "$vm:$remote/out/host/" || exit 1

env_args=()
for name in WRONG_KEY KEYCHAIN SCENARIOS HOST_TIMEOUT LP_MAX_INIT LP_MAX_STALL \
            LP_SETTLE LP_DOWNLOADS LP_URLS LP_VISITS MallocStackLogging HOST_ARGS; do
  [[ -n "${!name+x}" ]] && env_args+=("$name=$(printf %q "${!name}")")
done
command="$(printf '%q ' "$@")"
ssh "${ssh_opts[@]}" "$vm" \
  "security unlock-keychain -p admin login.keychain >/dev/null 2>&1;
   cd '$remote' && env ARC_TEST_IN_VM=1 ${env_args[*]:-} $command"
status=$?

mkdir -p "$root/tests/host/results" "$root/out/vm"
rsync -a -e "$rsync_ssh" "$vm:$remote/tests/host/results/" \
  "$root/tests/host/results/" 2>/dev/null
for dir in host large_profile stock-profile; do
  rsync -a -e "$rsync_ssh" --include '*.log' --include '*.json' \
    --include '*.png' --include '*.csv' --exclude '*/' --exclude '*' \
    "$vm:$remote/out/$dir/" "$root/out/vm/$dir/" 2>/dev/null
done
exit $status
