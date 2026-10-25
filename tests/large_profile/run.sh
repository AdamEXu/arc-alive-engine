#!/bin/bash
# Times startup on a synthetic large three-profile user-data-dir (integration
# report 002, finding 2). Holds the shared build lock while it builds and runs.
# The fixture is created once by the engine (out/large_profile/base), filled
# by populate.py, and copied fresh for every run.
# Usage: tests/large_profile/run.sh [--rebuild-fixture]
# Environment: LP_MAX_INIT (seconds until every profile's
# downloadManagerInitializedWithItems:, default 10), LP_MAX_STALL (longest
# main-thread stall after that, default 1.0), LP_SETTLE (seconds measured after
# startup, default 75 so that Chromium's first history expiry is included),
# LP_DOWNLOADS / LP_URLS / LP_VISITS (fixture size per profile, with
# --rebuild-fixture).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/large_profile"
app="$out/LargeProfileHost.app/Contents/MacOS/LargeProfileHost"
lock=/tmp/arc-alive-build.lock
mkdir -p "$out"

until mkdir "$lock" 2>/dev/null; do sleep 10; done
trap 'rmdir "$lock" 2>/dev/null' EXIT
"$here/build.sh" > "$out/build.log" 2>&1 || { tail -20 "$out/build.log"; exit 1; }

trash_if_exists() { if [[ -e "$1" ]]; then /usr/bin/trash "$1"; fi; }

if [[ "${1:-}" == --rebuild-fixture ]]; then
  trash_if_exists "$out/base"
fi
if [[ ! -d "$out/base" ]]; then
  timeout 120 "$app" --lp-profile-path="$out/base" --lp-create=3 \
    --use-mock-keychain > "$out/create.log" 2>&1
  python3 "$here/populate.py" "$out/base/User Data" \
    --downloads "${LP_DOWNLOADS:-3000}" --urls "${LP_URLS:-20000}" \
    --visits "${LP_VISITS:-50000}" || exit 1
fi
trash_if_exists "$out/run"
ditto "$out/base" "$out/run"
timeout 300 "$app" --lp-profile-path="$out/run" --use-mock-keychain \
  --lp-settle="${LP_SETTLE:-75}" \
  --enable-logging=stderr --v=0 > "$out/run.log" 2>&1
echo "host exit $?"
rmdir "$lock" 2>/dev/null
trap - EXIT

grep '^LP' "$out/run.log"
python3 - "$out/run.log" "${LP_MAX_INIT:-10}" "${LP_MAX_STALL:-1.0}" \
  "${LP_DOWNLOADS:-3000}" <<'EOF'
import re, sys
log, max_init, max_stall = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
downloads = int(sys.argv[4])
lines = [l.rstrip("\n") for l in open(log, errors="replace") if l.startswith("LP ")]
def find(event):
    return [l for l in lines if l.split()[1] == event]
def name(line):
    return re.match(r"LP \S+ (.*?) [0-9]+\.[0-9]+ ", line).group(1)
def field(line, key):
    return float(re.search(key + r"=([0-9.]+)", line).group(1))
def at(line):
    return float(re.match(r"LP \S+ (?:.*? )?([0-9.]+)( |$)", line).group(1))
status = 0
def check(ok, text):
    global status
    print(("ok    " if ok else "FAIL  ") + text)
    status |= 0 if ok else 1
contexts = find("context")
inits = find("downloads-initialized")
check(len(contexts) == 3, "three profiles loaded (%d)" % len(contexts))
check(len(inits) == len(contexts), "downloadManagerInitializedWithItems: for every profile")
# Chromium drops a few of the synthetic interrupted rows it cannot resume.
for l in inits:
    items = field(l, "items")
    check(items >= downloads * 0.9, "%s: %d download items" % (name(l), items))
done = find("all-downloads-initialized")
t = at(done[0]) if done else float("inf")
check(t <= max_init, "every profile's downloads initialized after %.1f s (max %.1f)" % (t, max_init))
for l in find("reads"):
    engines = field(l, "search-engines")
    check(engines > 0, "%s: getSearchEngines non-empty once loaded (%d)" % (name(l), engines))
for l in contexts:
    engines = field(l, "search-engines")
    check(engines > 0, "%s: getSearchEngines non-empty right after the lookup (%d)"
          % (name(l), engines))
stall = find("settled-max-stall")
s = float(stall[0].split()[2]) if stall else float("inf")
check(s <= max_stall, "longest main-thread stall after startup %.3f s (max %.1f)" % (s, max_stall))
sys.exit(status)
EOF
