#!/bin/bash
# Launches the test host, loads a URL, runs the given scenarios (comma
# separated, see scenario_*.m), quits and checks the result with check_run.py.
# Usage: tests/host/run.sh [url] [scenarios]
# Without scenarios the host saves screenshots and quits 8 s after the load.
set -euo pipefail
# Windowed tests run only inside the test VM (scripts/remote_test.sh).
if [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
  echo "error: windowed tests run only in the test VM; use scripts/remote_test.sh" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/host"
host_app="${HOST_APP:-$out/ArcAliveTestHost.app}"
url="${1:-https://example.com}"
scenarios="${2:-}"
profile="${HOST_PROFILE:-$out/profile}"
mkdir -p "$profile"

# Reset the clean-exit markers so that check_run.py sees this run's values.
python3 - "$profile/User Data" <<'EOF'
import json, os, sys
d = sys.argv[1]
for path, keys, value in (("Local State", ("user_experience_metrics", "stability", "exited_cleanly"), False),
                          ("Default/Preferences", ("profile", "exit_type"), "Crashed")):
    p = os.path.join(d, path)
    if not os.path.exists(p):
        continue
    data = json.load(open(p))
    node = data
    for k in keys[:-1]:
        node = node.setdefault(k, {})
    node[keys[-1]] = value
    json.dump(data, open(p, "w"))
EOF

# Keychain: the real Safe Storage path on a test item instead of the user's
# "Arc Safe Storage". KEYCHAIN=create (default): a fresh item per run that the
# engine creates and then reads (removed afterwards); an item made by another
# binary, including an earlier ad-hoc build of the host, would raise a
# Keychain access prompt. KEYCHAIN=real: a persistent item, for a host signed
# with a stable identity. KEYCHAIN=mock: Chromium's mock key. KEYCHAIN=keep:
# like create, but the item named by KEYCHAIN_SERVICE stays for the next run.
keychain_mode="${KEYCHAIN:-create}"
service="arc-alive Test Safe Storage"
# The VM has no audio or camera pass-through, and tests must never reach the
# host Mac's devices: capture uses Chromium's fake devices, and no test checks
# the media prompt itself.
args=(--enable-logging=stderr --v=0 --host-profile-path="$profile" --host-url="$url")
args+=(--use-fake-device-for-media-stream --use-fake-ui-for-media-stream)
case "$keychain_mode" in
  mock) args+=(--use-mock-keychain) ;;
  real)
    security find-generic-password -s "$service" -a Arc >/dev/null 2>&1 ||
      security add-generic-password -s "$service" -a Arc -A \
        -w "$(openssl rand -base64 16)"
    args+=(--arc-alive-keychain-service="$service") ;;
  create)
    service="arc-alive Test Safe Storage $(date +%s)"
    args+=(--arc-alive-keychain-service="$service") ;;
  keep)
    service="$KEYCHAIN_SERVICE"
    args+=(--arc-alive-keychain-service="$service") ;;
esac
# Bundled extensions only where a group tests them, so the shared profile
# stays as the other groups expect it.
if [[ ",$scenarios," == *,bundled_ubo,* ]]; then
  args+=("--host-resolver-rules=MAP *.test 127.0.0.1, MAP ib.adnxs.com 127.0.0.1")
else
  args+=(--arc-alive-bundled-extensions-dir="$out/no-bundled-extensions")
fi
if [[ -n "$scenarios" ]]; then
  args+=(--host-scenario="$scenarios")
  [[ ",$scenarios," == *,extensions,* || ",$scenarios," == *,idle_ext,* ]] &&
    args+=(--load-extension="$here/loadext")
  [[ ",$scenarios," == *,media,* || ",$scenarios," == *,widevine,* ]] &&
    args+=(--autoplay-policy=no-user-gesture-required)
  [[ ",$scenarios," == *,app_services,* || ",$scenarios," == *,lifecycle,* ]] &&
    args+=(--arc-alive-histogram-interval=5 --arc-alive-memory-sample-delay=8)
  if [[ ",$scenarios," == *,import,* ]]; then
    python3 "$here/import_fixture.py" create "$out/import-fixture"
    args+=(--arc-alive-import-root="$out/import-fixture"
           --arc-alive-import-keychain-prefix="arc-alive-import-test-$(date +%s)-")
  fi
  [[ ",$scenarios," == *,native_windows,* || ",$scenarios," == *,crx_open,* ]] &&
    args+=(--arc-alive-native-window-probes)
  [[ ",$scenarios," == *,ax_boot,* ]] && args+=(--host-ax-at-boot=1 --force-renderer-accessibility)
  [[ ",$scenarios," == *,save_page,* ]] &&
    args+=(--arc-alive-test-select-file="$out/save-page-select-file")
  [[ ",$scenarios," == *,boosts,* ]] &&
    args+=(--custom-boost-ide=http://127.0.0.1:19791/boost_ide --host-boost-port=19791)
  [[ ",$scenarios," == *,soak* ]] && args+=("--host-resolver-rules=MAP *.test 127.0.0.1")
  [[ ",$scenarios," == *,wc_core,* ]] && args+=("--host-resolver-rules=MAP arcalive.test 127.0.0.1")
  if [[ ",$scenarios," == *,shared_connection,* ]]; then
    flow_dir="$out/flow"
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$flow_dir"
    "$host_app/Contents/Resources/flow/flow_server" -certonly -dir "$flow_dir"
    args+=(--autoplay-policy=no-user-gesture-required
           "--host-resolver-rules=MAP flow.test 127.0.0.1, MAP flow3.test 127.0.0.1"
           --origin-to-force-quic-on=flow3.test:19444
           "--ignore-certificate-errors-spki-list=$(cat "$flow_dir/spki.txt")"
           --host-flow-dir="$flow_dir")
  fi
else
  args+=(--host-screenshot="$out/screenshot.png" --host-quit-after=8)
fi
if [[ -n "${HOST_ARGS:-}" ]]; then
  read -ra extra_args <<< "$HOST_ARGS"
  args+=("${extra_args[@]}")
fi
host_handlers() {
  pgrep -f "$host_app/.*/chrome_crashpad_handler" | sort || true
}
handlers_before="$(host_handlers)"
handler_seen=0
crash_dumps="$out/crashpad-dumps"
python3 - "$crash_dumps" <<'EOF'
import shutil, sys
shutil.rmtree(sys.argv[1], ignore_errors=True)
EOF
timeout="${HOST_TIMEOUT:-300}"
if [[ ",$scenarios," == *,soak* ]]; then
  soak_seconds=600
  [[ ",$scenarios," == *,soak_short,* ]] && soak_seconds=60
  [[ "${HOST_ARGS:-}" =~ --host-soak-seconds=([0-9]+) ]] && soak_seconds="${BASH_REMATCH[1]}"
  (( timeout < soak_seconds + 300 )) && timeout=$((soak_seconds + 300))
fi
BREAKPAD_DUMP_LOCATION="$crash_dumps" \
  "$host_app/Contents/MacOS/ArcAliveTestHost" "${args[@]}" \
  > "$out/run.log" 2>&1 &
host_pid=$!
timed_out=0
elapsed=0
while kill -0 "$host_pid" 2>/dev/null; do
  if (( handler_seen == 0 )) &&
     [[ -n "$(comm -13 <(echo "$handlers_before") <(host_handlers))" ]]; then
    handler_seen=1
  fi
  if (( elapsed >= timeout )); then
    timed_out=1
    kill -TERM "$host_pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$host_pid" 2>/dev/null || break
      sleep 1
    done
    kill -KILL "$host_pid" 2>/dev/null || true
    break
  fi
  sleep 1
  elapsed=$((elapsed + 1))
done
wait "$host_pid" 2>/dev/null || true
grep -E '^\[host|CHECK' "$out/run.log" | tail -n 60
status=0
if (( timed_out )); then
  echo "FAIL  host timed out after ${timeout} s (HOST_TIMEOUT)"
  status=1
fi
python3 "$here/check_run.py" "$out/run.log" "$profile" || status=1
# A page server that outlives the host keeps the host's exception port (and
# so its crashpad handler pair) alive.
servers="$(pgrep -f 'http.server [0-9]+ --bind 127.0.0.1 --directory .*(arc-alive|tests/host/pages)' || true)"
if [[ -n "$servers" ]]; then
  echo "FAIL  page servers stopped with the host ($(echo $servers | wc -w | tr -d ' ') left)"
  status=1
  kill $servers 2>/dev/null || true
fi
for _ in $(seq 1 30); do
  leftover="$(comm -13 <(echo "$handlers_before") <(host_handlers))"
  [[ -z "$leftover" ]] && break
  sleep 0.5
done
if (( handler_seen == 0 )) && [[ -z "$leftover" ]]; then
  echo "ok    no crashpad handler process started"
else
  echo "FAIL  no crashpad handler process started"
  status=1
fi
dump_entries=""
if [[ -d "$crash_dumps" ]]; then
  dump_entries="$(find "$crash_dumps" -mindepth 1 -print -quit)"
fi
if [[ -z "$dump_entries" ]]; then
  echo "ok    no crashpad dumps or database files written"
else
  echo "FAIL  no crashpad dumps or database files written ($dump_entries)"
  status=1
fi
if [[ ",$scenarios," == *,import,* ]]; then
  python3 "$here/import_fixture.py" verify "$profile" || status=1
fi
if [[ "$keychain_mode" == mock ]]; then
  echo "skip  keychain item check does not apply with KEYCHAIN=mock"
elif security find-generic-password -s "$service" -a Arc >/dev/null 2>&1; then
  echo "ok    keychain item \"$service\" / Arc exists"
else
  echo "FAIL  keychain item \"$service\" / Arc exists"; status=1
fi
if [[ "$keychain_mode" == create ]]; then
  security delete-generic-password -s "$service" -a Arc >/dev/null 2>&1 || true
fi
exit $status
