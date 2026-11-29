#!/bin/bash
# Bundled uBlock Origin across simulated engine updates, on one fresh profile:
#   1  first run: the framework's uBO installs, blocks, and a site is trusted
#   2  engine carrying a newer uBO: updated in place, settings kept; disabled
#   3  newer again: updated, still disabled; removed
#   4  newer again: not reinstalled
# Phases 2 to 4 point --arc-alive-bundled-extensions-dir at a copy of the
# framework's release with a higher manifest version (bundled_fixture.py).
# Logs: tests/host/results/bundled_ubo-<phase>-{check.txt,run.log}.
set -uo pipefail
if [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
  echo "error: windowed tests run only in the test VM; use scripts/remote_test.sh" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/host"
work="$out/bundled"
port=19801
ubo_id=lgcmfmbjfpdmlpamhngpdpbdakjgmibd
bundled="$out/ArcAliveTestHost.app/Contents/Frameworks/ArcCore.framework/Resources/bundled-extensions"
python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$work"
mkdir -p "$work" "$here/results"
python3 "$here/bundled_fixture.py" make "$bundled" "$work" 1.77.4.1 1.77.4.2 1.77.4.3 >/dev/null || exit 1
: > "$work/requests.log"
python3 "$here/ad_server.py" "$port" "$work/requests.log" &
server=$!
trap 'kill $server 2>/dev/null; wait $server 2>/dev/null
  security delete-generic-password -s "$KEYCHAIN_SERVICE" -a Arc >/dev/null 2>&1' EXIT

# A fresh Safe Storage key per launch (run.sh's default) would invalidate the
# profile's protected preferences, extension state included, on every relaunch.
export KEYCHAIN=keep KEYCHAIN_SERVICE="arc-alive Test Safe Storage bundled $(date +%s)"
status=0
total=0
failed=0
phase_dirs=("" "" "$work/1.77.4.1" "$work/1.77.4.2" "$work/1.77.4.3")
for phase in 1 2 3 4; do
  args="--host-bundled-phase=$phase --host-ad-log=$work/requests.log --host-ad-port=$port"
  [[ -n "${phase_dirs[$phase]}" ]] && args+=" --arc-alive-bundled-extensions-dir=${phase_dirs[$phase]}"
  HOST_PROFILE="$work/profile" HOST_ARGS="$args ${HOST_ARGS:-}" \
    "$here/run.sh" "http://a.test:$port/blank" bundled_ubo \
    > "$here/results/bundled_ubo-$phase-check.txt" 2>&1 || status=1
  cp "$out/run.log" "$here/results/bundled_ubo-$phase-run.log"
  line="$(grep -m1 'host checks' "$here/results/bundled_ubo-$phase-check.txt")"
  echo "phase $phase: $line"
  read -r n _ _ f _ <<< "$line"
  total=$((total + ${n:-0}))
  failed=$((failed + ${f:-1}))
  grep -E '^(FAIL|ok) ' "$here/results/bundled_ubo-$phase-check.txt" | grep -v '^ok ' || true
done
state="$work/profile/User Data/Default"
python3 "$here/bundled_fixture.py" state "$state" "$ubo_id" removed true || status=1
python3 "$here/bundled_fixture.py" state "$state" "$ubo_id" installed_version '"1.77.4.2"' || status=1
echo "$total host checks, $failed failed"
exit $status
