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

args=(--use-mock-keychain --enable-logging=stderr --v=0
      --host-profile-path="$profile" --host-url="$url")
if [[ -n "$scenarios" ]]; then
  args+=(--host-scenario="$scenarios")
else
  args+=(--host-screenshot="$out/screenshot.png" --host-quit-after=8)
fi
"$out/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost" "${args[@]}" \
  > "$out/run.log" 2>&1 || true
grep -E '^\[host|CHECK' "$out/run.log" | tail -n 60
python3 "$here/check_run.py" "$out/run.log" "$profile"
