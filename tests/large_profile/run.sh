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
# Windowed tests run only inside the test VM (scripts/remote_test.sh).
if [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
  echo "error: windowed tests run only in the test VM; use scripts/remote_test.sh" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
source "$root/scripts/env.sh"
out="$root/out/large_profile"
app="$out/LargeProfileHost.app/Contents/MacOS/LargeProfileHost"
lock="${TMPDIR:-/tmp}/arc-alive-build.lock"
# coreutils timeout is not part of macOS.
run_with_timeout() { perl -e 'alarm shift; exec @ARGV' "$@"; }
mkdir -p "$out"

until mkdir "$lock" 2>/dev/null; do sleep 10; done
trap 'rmdir "$lock" 2>/dev/null' EXIT
"$here/build.sh" > "$out/build.log" 2>&1 || { tail -20 "$out/build.log"; exit 1; }

trash_if_exists() { if [[ -e "$1" ]]; then /usr/bin/trash "$1"; fi; }

if [[ "${1:-}" == --rebuild-fixture ]]; then
  trash_if_exists "$out/base"
fi
if [[ ! -d "$out/base" ]]; then
  run_with_timeout 120 "$app" --lp-profile-path="$out/base" --lp-create=3 \
    --use-mock-keychain > "$out/create.log" 2>&1
  python3 "$here/populate.py" "$out/base/User Data" \
    --downloads "${LP_DOWNLOADS:-3000}" --urls "${LP_URLS:-20000}" \
    --visits "${LP_VISITS:-50000}" || exit 1
fi
trash_if_exists "$out/run"
ditto "$out/base" "$out/run"
run_with_timeout 300 "$app" --lp-profile-path="$out/run" --use-mock-keychain \
  --lp-settle="${LP_SETTLE:-75}" \
  --use-fake-device-for-media-stream --use-fake-ui-for-media-stream --enable-logging=stderr --v=0 > "$out/run.log" 2>&1
echo "host exit $?"
rmdir "$lock" 2>/dev/null
trap - EXIT

grep '^LP' "$out/run.log" | grep -v '^LP stall-stack'
python3 - "$out/run.log" "$CHROMIUM_SRC/$OUT_DIR/ArcCore.framework/Versions/A/ArcCore" <<'EOF'
import subprocess, sys
lines = [l.split() for l in open(sys.argv[1], errors="replace") if l.startswith("LP stall-stack ")]
offsets = sorted({f.split("+")[1] for l in lines for f in l[4:] if f.startswith("ArcCore+")})
names = {}
if offsets:
    out = subprocess.run(["atos", "-o", sys.argv[2], "-offset"] + offsets,
                         capture_output=True, text=True).stdout.splitlines()
    names = dict(zip(offsets, out))
for l in lines:
    print("stall stack at %s (%s):" % (l[2], l[3]))
    for f in l[4:30]:
        image, _, off = f.partition("+")
        print("    " + (names.get(off, f) if image == "ArcCore" else f))
EOF
python3 - "$out/run.log" "${LP_MAX_INIT:-10}" "${LP_MAX_STALL:-1.0}" \
  "${LP_DOWNLOADS:-3000}" "${LP_MAX_BOOT:-3}" "${LP_MAX_FIRST:-5}" \
  "${LP_MAX_STARTUP_STALL:-0.5}" <<'EOF'
import re, sys
log, max_init, max_stall = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
downloads = int(sys.argv[4])
max_boot, max_first, max_startup_stall = map(float, sys.argv[5:8])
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
updated = {name(l) for l in find("search-engines-updated") if field(l, "count") > 0}
for l in contexts:
    engines = field(l, "search-engines")
    # An early call may come before the keyword database is read; the
    # update callback then follows (integration report 002).
    check(engines > 0 or name(l) in updated,
          "%s: getSearchEngines non-empty right after the lookup, or updated "
          "once the keywords load (%d)" % (name(l), engines))
boot = find("did-initialize")
t = at(boot[0]) if boot else float("inf")
check(t <= max_boot, "didInitializeBrowserProcess after %.2f s (max %.1f)" % (t, max_boot))
first = find("first-contents-ready")
t = at(first[0]) if first else float("inf")
check(t <= max_first, "first web contents loaded after %.2f s (max %.1f)" % (t, max_first))
startup = find("startup-max-stall")
s = float(startup[0].split()[2]) if startup else float("inf")
check(s <= max_startup_stall, "longest main-thread stall from didInitializeBrowserProcess to the last profile loaded %.3f s (max %.1f)"
      % (s, max_startup_stall))
stall = find("settled-max-stall")
s = float(stall[0].split()[2]) if stall else float("inf")
check(s <= max_stall, "longest main-thread stall after startup %.3f s (max %.1f)" % (s, max_stall))
sys.exit(status)
EOF
