#!/bin/bash
# Launches the test host, loads a URL, runs the given scenarios (comma
# separated, see scenario_*.m), quits and checks the result with check_run.py.
# Usage: tests/host/run.sh [url] [scenarios]
# Without scenarios the host saves screenshots and quits 8 s after the load.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/host"
url="${1:-https://example.com}"
scenarios="${2:-}"
profile="$out/profile"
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
# with a stable identity. KEYCHAIN=mock: Chromium's mock key.
keychain_mode="${KEYCHAIN:-create}"
service="arc-alive Test Safe Storage"
args=(--enable-logging=stderr --v=0 --host-profile-path="$profile" --host-url="$url")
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
esac
if [[ -n "$scenarios" ]]; then
  args+=(--host-scenario="$scenarios")
  [[ ",$scenarios," == *,extensions,* ]] && args+=(--load-extension="$here/loadext")
  [[ ",$scenarios," == *,web_contents,* ]] && args+=(--disable-popup-blocking)
  [[ ",$scenarios," == *,media,* ]] && args+=(--autoplay-policy=no-user-gesture-required)
else
  args+=(--host-screenshot="$out/screenshot.png" --host-quit-after=8)
fi
"$out/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost" "${args[@]}" \
  > "$out/run.log" 2>&1 || true
grep -E '^\[host|CHECK' "$out/run.log" | tail -n 60
status=0
python3 "$here/check_run.py" "$out/run.log" "$profile" || status=$?
if security find-generic-password -s "$service" -a Arc >/dev/null 2>&1; then
  echo "ok    keychain item \"$service\" / Arc exists"
else
  echo "FAIL  keychain item \"$service\" / Arc exists"; status=1
fi
if [[ "$keychain_mode" == create ]]; then
  security delete-generic-password -s "$service" -a Arc >/dev/null 2>&1 || true
fi
exit $status
