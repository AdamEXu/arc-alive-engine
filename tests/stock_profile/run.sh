#!/bin/bash
# Starts the test host on a synthetic stock-written user-data-dir
# (tools/make_stock_profile.py) with a matching per-run Safe Storage item and
# checks that nothing was reset or rewritten (check_profile.py).
# Usage: tests/stock_profile/run.sh [scenarios]
# KEYCHAIN=create (default): a per-run item "arc-alive Stock Profile Test <t>"
# that the engine itself creates with the profile's password
# (--arc-alive-keychain-create-password), so the ad-hoc signed host reads it
# without a Keychain prompt; an item added with security(1) prompts.
# KEYCHAIN=mock: Chromium's mock key ("mock_password", --use-mock-keychain).
# WRONG_KEY=1: the profile is written with one Safe Storage password and the
# engine runs with another, so every encrypted hash fails (Q74, 11.1) and the
# enforced tracked preferences must reset.
# Default scenario: stock_profile (loads all three profiles). SCENARIOS="" runs
# without scenarios (the host quits 8 s after its first load), for hosts built
# before scenario_stock_profile.m existed.
set -euo pipefail
# Windowed tests run only inside the test VM (scripts/remote_test.sh).
if [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
  echo "error: windowed tests run only in the test VM; use scripts/remote_test.sh" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/stock-profile"
host="$root/out/host/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost"
host_domain="net.arc-alive.TestHost"
scenarios="${1-${SCENARIOS-stock_profile}}"
timeout_s="${TIMEOUT:-120}"

mkdir -p "$out"
[[ -e "$out/profile" ]] && /usr/bin/trash "$out/profile"
user_data="$out/profile/User Data"

keychain_mode="${KEYCHAIN:-create}"
service="arc-alive Stock Profile Test $(date +%s)"
if [[ "$keychain_mode" == mock ]]; then
  password="mock_password"
  keychain_args=(--use-mock-keychain)
else
  password="$(openssl rand -base64 16)"
  keychain_args=(--arc-alive-keychain-service="$service"
                 --arc-alive-keychain-create-password="$password")
fi
profile_password="$password"
check_args=()
if [[ -n "${WRONG_KEY:-}" && "$keychain_mode" != mock ]]; then
  profile_password="$(openssl rand -base64 16)"
  check_args=(--expect-reset)
  keychain_args+=(--host-expect-pref-reset=1)
fi
python3 "$here/check_seed.py"

had_defaults=0
old_disabled="$(defaults read "$host_domain" chromiumDisabledFeatures 2>/dev/null)" && had_defaults=1
defaults write "$host_domain" chromiumDisabledFeatures -string "CATransactionV2"

cleanup() {
  security delete-generic-password -s "$service" -a Arc >/dev/null 2>&1 || true
  if [[ $had_defaults == 1 ]]; then
    defaults write "$host_domain" chromiumDisabledFeatures -string "$old_disabled"
  else
    defaults delete "$host_domain" chromiumDisabledFeatures >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

python3 "$root/tools/make_stock_profile.py" create "$user_data" \
  --password "$profile_password" --extension-dir "$here/fixtures/unpacked"
python3 "$root/tools/make_stock_profile.py" snapshot "$user_data" "$out/before.json"
[[ -e "$out/profile-before" ]] && /usr/bin/trash "$out/profile-before"
cp -R "$out/profile" "$out/profile-before"

args=(--use-fake-device-for-media-stream --use-fake-ui-for-media-stream
      --enable-logging=stderr --v=0 --host-profile-path="$out/profile"
      --host-url=about:blank "${keychain_args[@]}")
if [[ -n "$scenarios" ]]; then
  args+=(--host-scenario="$scenarios")
else
  args+=(--host-quit-after=8)
fi
"$host" "${args[@]}" > "$out/run.log" 2>&1 &
pid=$!
for ((i = 0; i < timeout_s * 10; i++)); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
if kill -0 "$pid" 2>/dev/null; then
  echo "FAIL  host still running after ${timeout_s}s; killed"
  kill -9 "$pid" 2>/dev/null || true
fi
wait "$pid" 2>/dev/null || true

grep -E '^\[host|CHECK' "$out/run.log" | tail -n 40 || true
python3 "$here/check_profile.py" "$out/run.log" "$user_data" "$out/before.json" \
  --password "$password" ${check_args[@]+"${check_args[@]}"}
