#!/bin/bash
# Bundled uBlock Origin across simulated engine updates, on one fresh profile:
#   1  first run: the framework's uBO installs, blocks, and a site is trusted
#   2  engine carrying a newer uBO: updated in place, settings kept; disabled
#   3  newer again: updated, still disabled; removed
#   4  newer again: not reinstalled
# Then one fresh profile per coexistence case, filled by a "setup" launch with
# no bundled copy: an extension under a known store id, a sideloaded uBlock
# Origin (then removed), a disabled sideloaded one, uBlock Origin Lite, and
# extensions with similar names (plus the arc://extensions Safety Check).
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
python3 "$here/bundled_fixture.py" extensions "$bundled" "$work/ext" >/dev/null || exit 1
mkdir -p "$work/none"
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
# launch <profile name> <result name> <host args>
launch() {
  local name="$1" result="$2" args="$3"
  HOST_PROFILE="$work/$name" HOST_ARGS="$args --host-ad-log=$work/requests.log --host-ad-port=$port ${HOST_ARGS:-}" \
    "$here/run.sh" "http://a.test:$port/blank" bundled_ubo \
    > "$here/results/bundled_ubo-$result-check.txt" 2>&1 || status=1
  cp "$out/run.log" "$here/results/bundled_ubo-$result-run.log"
  local line n f
  line="$(grep -m1 'host checks' "$here/results/bundled_ubo-$result-check.txt")"
  echo "$result: $line"
  read -r n _ _ f _ <<< "$line"
  total=$((total + ${n:-0}))
  failed=$((failed + ${f:-1}))
  grep -E '^(FAIL|ok) ' "$here/results/bundled_ubo-$result-check.txt" | grep -v '^ok ' || true
}
check_state() {
  python3 "$here/bundled_fixture.py" "$@" || { status=1; failed=$((failed + 1)); }
  total=$((total + 1))
}

phase_dirs=("" "" "$work/1.77.4.1" "$work/1.77.4.2" "$work/1.77.4.3")
for phase in 1 2 3 4; do
  args="--host-bundled-phase=$phase"
  [[ -n "${phase_dirs[$phase]}" ]] && args+=" --arc-alive-bundled-extensions-dir=${phase_dirs[$phase]}"
  launch profile "$phase" "$args"
done
state="$work/profile/User Data/Default"
check_state state "$state" "$ubo_id" removed true
check_state state "$state" "$ubo_id" installed_version '"1.77.4.2"'

empty="--arc-alive-bundled-extensions-dir=$work/none"
sideload="$work/ext/sideload/uBlock0.chromium"

ids="--host-bundled-ids=$work/store.ids"
launch store store-setup "--host-bundled-phase=setup --host-bundled-setup=$work/ext/plain $ids $empty"
launch store store-skip "--host-bundled-phase=skip $ids --host-bundled-label=a_store_copy --arc-alive-test-other-ublock-ids=$(head -1 "$work/store.ids")"
check_state state-contains "$work/store/User Data/Default" "$ubo_id" skipped "$(head -1 "$work/store.ids") (store id)"

ids="--host-bundled-ids=$work/sideload.ids"
launch sideload sideload-setup "--host-bundled-phase=setup --host-bundled-setup=$sideload $ids $empty"
launch sideload sideload-skip "--host-bundled-phase=skip $ids --host-bundled-label=a_sideloaded_uBlock_Origin --host-bundled-remove-setup=1"
launch sideload sideload-after-removal "--host-bundled-phase=skip --host-bundled-label=a_removed_sideloaded_uBlock_Origin --arc-alive-bundled-extensions-dir=$work/1.77.4.1"
check_state state-contains "$work/sideload/User Data/Default" "$ubo_id" skipped "(matched by manifest)"

ids="--host-bundled-ids=$work/disabled.ids"
launch disabled disabled-setup "--host-bundled-phase=setup --host-bundled-setup=$sideload --host-bundled-setup-disable=1 $ids $empty"
launch disabled disabled-skip "--host-bundled-phase=skip --host-bundled-setup-disable=1 $ids --host-bundled-label=a_disabled_sideloaded_uBlock_Origin"
check_state state-contains "$work/disabled/User Data/Default" "$ubo_id" skipped "(matched by manifest)"

ids="--host-bundled-ids=$work/lite.ids"
launch lite lite-setup "--host-bundled-phase=setup --host-bundled-setup=$work/ext/lite $ids $empty"
launch lite lite-1 "--host-bundled-phase=lite1 $ids"
launch lite lite-2 "--host-bundled-phase=lite2 $ids --arc-alive-bundled-extensions-dir=$work/1.77.4.1"
check_state state "$work/lite/User Data/Default" "$ubo_id" ublock_lite '"disabled"'

ids="--host-bundled-ids=$work/similar.ids"
launch similar similar-setup "--host-bundled-phase=setup --host-bundled-setup=$work/ext/similar-tools,$work/ext/similar-name $ids $empty"
launch similar similar "--host-bundled-phase=similar $ids"
check_state state "$work/similar/User Data/Default" "$ubo_id" ublock_lite '"not installed"'

echo "$total host checks, $failed failed"
exit $status
