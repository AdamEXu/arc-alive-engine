#!/bin/bash
# Moves the Chromium checkout to a new tag (default: the current Chrome stable
# for Mac), reapplies chromium-patches/, builds and packages the fast or the
# official configuration, checks the framework and writes RELEASE-NOTES.md. Resumable: progress is kept in
# out/update/state and finished steps are skipped on the next run.
set -euo pipefail
source "$(dirname "$0")/env.sh"

usage() {
  cat <<'EOF'
Usage: scripts/update_chromium.sh [options] [tag]

Updates Chromium to <tag> (default: the current Chrome stable for Mac from
chromiumdash), reapplies chromium-patches/, builds and packages the fast
configuration (build/args.gn, out/Release) or with --official the release
configuration (build/args.official.gn with the PGO profile, out/OfficialPGO),
runs tests/check_framework.py and writes RELEASE-NOTES.md next to the package.
Build directories are never cleaned, so a point release within a milestone is
an incremental build. Rerun the same command to resume after a failure or a
patch conflict.

Options:
  --dry-run   show the current and target versions and the plan, change nothing
  --status    print the update state file
  --official  build the official configuration (for the package that gets
              installed); the default is the fast development configuration
  --newest    target the newest tag on origin instead of Mac stable
  --vm        also run the VM test cycle (alive-lab) if the VM answers
  --force     run every step even if already done or already current
  --restart   discard the state of an unfinished update to another tag
  --rollback  return the checkout to the tag recorded before the update
  -h, --help  show this help

Environment: JOBS (build parallelism, default 6), SYNC_JOBS (gclient sync
parallelism, default 4), ARC_TEST_VM (default alive-lab), DIST_DIR (absolute
package directory, default out/dist).
Exit codes: 0 done, 1 error, 3 patch conflict, 4 framework check or VM tests failed.
Only Apple Silicon (arm64) builds are produced.
EOF
}

mode=update force=0 restart=0 vm=0 target_arg="" config=fast newest=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) mode=dry-run ;;
    --status) mode=status ;;
    --rollback) mode=rollback ;;
    --force) force=1 ;;
    --restart) restart=1 ;;
    --vm) vm=1 ;;
    --official) config=official ;;
    --newest) newest=1 ;;
    -*) echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
    *) target_arg="$1" ;;
  esac
  shift
done

JOBS="${JOBS:-6}"
SYNC_JOBS="${SYNC_JOBS:-4}"
root="$ARC_ALIVE_ROOT"
state_dir="$root/out/update"
state="$state_dir/state"
env_file="$root/scripts/env.sh"
if [[ "$config" == official ]]; then
  build_out=out/OfficialPGO
  build_args="$root/build/args.official.gn"
else
  build_out=out/Release
  build_args="$root/build/args.gn"
fi
export DIST_DIR
dist_fw="$DIST_DIR/ArcCore.framework"
notes="$DIST_DIR/RELEASE-NOTES.md"
vm_host="${ARC_TEST_VM:-alive-lab}"
lock="${TMPDIR:-/tmp}/arc-alive-build.lock"
logfile=/dev/null

if [[ "$mode" == status ]]; then
  if [[ -f "$state" ]]; then cat "$state"; else echo "no update in progress or recorded ($state missing)"; fi
  exit 0
fi

if [[ ! -d /Volumes/T9 ]]; then
  echo "/Volumes/T9 is not mounted; the Chromium checkout lives there. Connect the drive and rerun." >&2
  exit 1
fi
[[ -d "$CHROMIUM_SRC/.git" ]] || { echo "error: no Chromium checkout at $CHROMIUM_SRC" >&2; exit 1; }
gclient_root="$(dirname "$CHROMIUM_SRC")"

say() { echo "$*" | tee -a "$logfile"; }
die() { echo "error: $*" | tee -a "$logfile" >&2; exit 1; }

state_get() { [[ -f "$state" ]] && sed -n "s/^$1=//p" "$state" | tail -1 || true; }
state_set() {
  mkdir -p "$state_dir"
  { [[ -f "$state" ]] && grep -v "^$1=" "$state" || true; echo "$1=$2"; } > "$state.tmp"
  mv "$state.tmp" "$state"
}
step_done() { [[ " $(state_get steps) " == *" $1 "* ]]; }
mark_done() {
  local d; d="$(state_get steps)"
  state_set steps "${d:+$d }$1"
  say "== step $1 done"
}

unmark() {
  local keep="" s
  for s in $(state_get steps); do
    [[ " $* " == *" $s "* ]] || keep="${keep:+$keep }$s"
  done
  state_set steps "$keep"
}
# shellcheck disable=SC2016
file_tag() { sed -n 's/^CHROMIUM_TAG="${CHROMIUM_TAG:-\(.*\)}"$/\1/p' "$env_file"; }
set_file_tag() {
  sed -i '' "s/^CHROMIUM_TAG=\"\${CHROMIUM_TAG:-[^}]*}\"$/CHROMIUM_TAG=\"\${CHROMIUM_TAG:-$1}\"/" "$env_file"
  [[ "$(file_tag)" == "$1" ]] || die "could not set CHROMIUM_TAG in $env_file"
}
tree_version() {
  sed -n 's/^MAJOR=//p;s/^MINOR=//p;s/^BUILD=//p;s/^PATCH=//p' "$CHROMIUM_SRC/chrome/VERSION" | paste -sd. -
}
src_head() { git -C "$CHROMIUM_SRC" rev-parse HEAD; }
package_version() {
  local plist="$dist_fw/Versions/A/Resources/Info.plist"
  [[ -f "$plist" ]] || { echo none; return; }
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || echo none
}
# Asks per major version from the current one upward: a prefix lets the server
# send a few hundred refs instead of every tag.
newest_tag() {
  local major="${1%%.*}" found newest=""
  while :; do
    found="$(git -C "$CHROMIUM_SRC" ls-remote --tags origin "refs/tags/$major.*" | awk '{print $2}' |
      sed -n 's|^refs/tags/\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$|\1|p' |
      sort -V | tail -1)"
    [[ -n "$found" ]] || break
    newest="$found"
    major=$((major + 1))
  done
  echo "$newest"
}
# The Chrome stable release for Mac; its version is also the Chromium tag.
stable_url='https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1'
stable_version() {
  curl -fsS --max-time 30 "$stable_url" |
    python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["version"])'
}
tag_sha() {
  local refs
  refs="$(git -C "$CHROMIUM_SRC" ls-remote origin "refs/tags/$1" "refs/tags/$1^{}")"
  { grep '\^{}$' <<< "$refs" || head -1 <<< "$refs"; } | head -1 | cut -f1
}

patches() { ls "$root"/chromium-patches/*.patch; }
patch_files() { git -C "$CHROMIUM_SRC" apply --numstat "$1" | cut -f3; }
patch_state() {
  if git -C "$CHROMIUM_SRC" apply --reverse --check "$1" 2>/dev/null; then echo applied
  elif git -C "$CHROMIUM_SRC" apply --check "$1" 2>/dev/null; then echo clean
  else echo dirty; fi
}
patch_summary() {
  local p applied=0 clean=0 dirty=()
  for p in $(patches); do
    case "$(patch_state "$p")" in
      applied) applied=$((applied + 1)) ;;
      clean) clean=$((clean + 1)) ;;
      *) dirty+=("$(basename "$p")") ;;
    esac
  done
  echo "$applied applied, $clean not applied, ${#dirty[@]} differing from the tree${dirty[0]+: ${dirty[*]}}"
}
tree_patched() {
  local p
  for p in $(patches); do [[ "$(patch_state "$p")" == applied ]] || return 1; done
}

take_lock() {
  if ! mkdir "$lock" 2>/dev/null; then
    say "waiting for $lock (another build or test cycle is running)"
    until mkdir "$lock" 2>/dev/null; do sleep 10; done
  fi
  trap 'rmdir "$lock" 2>/dev/null || true' EXIT
}

revert_patches() {
  local p name dirty=() leftover discardable=" ${1:-} "
  leftover="$(git -C "$CHROMIUM_SRC" status --porcelain --untracked-files=no --ignore-submodules=all)"
  if [[ -z "$leftover" ]]; then
    "$root/scripts/reset_chromium.sh" >> "$logfile" 2>&1 || die "scripts/reset_chromium.sh failed, see $logfile"
    return 0
  fi
  for p in $(patches); do
    name="$(basename "$p")"
    [[ "$(patch_state "$p")" == dirty && "$discardable" != *" $name "* ]] && dirty+=("$name")
  done
  if [[ ${#dirty[@]} -gt 0 ]]; then
    die "the tree's changes for ${dirty[*]} differ from chromium-patches/. Run scripts/export_patches.sh (or discard the edits) first so no work is lost."
  fi
  "$root/scripts/reset_chromium.sh" >> "$logfile" 2>&1 || die "scripts/reset_chromium.sh failed, see $logfile"
  leftover="$(git -C "$CHROMIUM_SRC" status --porcelain --untracked-files=no --ignore-submodules=all)"
  [[ -z "$leftover" ]] || die "Chromium has changes outside chromium-patches/, refusing to sync:
$leftover"
}

# A tag or branch revision makes gclient fetch every ref of the shallow src
# repository, which can stall for hours; fetching the one commit first and
# syncing to its sha does not.
sync_to() {
  say "fetching src $1 (log: $logfile)"
  $(command -v timeout >/dev/null && echo timeout 3600) git -C "$CHROMIUM_SRC" fetch --depth=1 --no-tags origin "$1" >> "$logfile" 2>&1 ||
    die "git fetch of $1 failed, see $logfile"
  say "gclient sync to src@$1 (log: $logfile)"
  (cd "$gclient_root" && gclient sync --nohooks --no-history -D -j "$SYNC_JOBS" --revision "src@$1") >> "$logfile" 2>&1 ||
    die "gclient sync failed, see $logfile"
  say "gclient runhooks"
  (cd "$gclient_root" && gclient runhooks) >> "$logfile" 2>&1 || die "gclient runhooks failed, see $logfile"
}

link_engine() {
  local link="$CHROMIUM_SRC/arc"
  if [[ -e "$link" && ! -L "$link" ]]; then die "$link exists and is not a symlink"; fi
  ln -sfn "$root/engine" "$link"
}

# Applies every patch, merging with --3way when plain apply fails, and leaves
# the index at HEAD so scripts/export_patches.sh (git diff) sees the result.
apply_patches() {
  local tag="$1" p f name out files unmerged report="" failed=() known
  known=" $(state_get conflicts) "
  if grep -lE '^\+(<<<<<<<|>>>>>>>) ' "$root"/chromium-patches/*.patch >/dev/null 2>&1; then
    die "conflict markers were exported into: $(grep -lE '^\+(<<<<<<<|>>>>>>>) ' "$root"/chromium-patches/*.patch | xargs -n1 basename | tr '\n' ' ')"
  fi
  link_engine
  cd "$CHROMIUM_SRC"
  for p in $(patches); do
    name="$(basename "$p")"
    files=()
    while IFS= read -r f; do files+=("$f"); done < <(patch_files "$p")
    if git apply --reverse --check "$p" 2>/dev/null; then
      say "already applied: $name"
    elif [[ "$known" == *" $name "* ]]; then
      failed+=("$name")
      report+="  $name: still unresolved (tree does not match the patch; fix the tree, then run scripts/export_patches.sh)"$'\n'
    elif git apply --check "$p" 2>/dev/null; then
      git apply "$p"
      say "applied: $name"
    elif out="$(git apply --3way "$p" 2>&1)"; then
      git reset -q -- "${files[@]}"
      say "applied with --3way: $name"
    else
      unmerged=()
      while IFS= read -r f; do unmerged+=("$f"); done < <(git diff --name-only --diff-filter=U -- "${files[@]}" 2>/dev/null)
      git reset -q -- "${files[@]}" 2>/dev/null || true
      failed+=("$name")
      if [[ ${#unmerged[@]} -gt 0 ]]; then
        report+="  $name: conflicts in ${unmerged[*]}"$'\n'
        report+="$(grep -nE '^(<<<<<<<|>>>>>>>) ' "${unmerged[@]}" 2>/dev/null | sed 's/^/      /')"$'\n'
      else
        report+="  $name: did not apply at all, port it by hand:"$'\n'"$(printf '%s\n' "$out" | sed 's/^/      /')"$'\n'
      fi
    fi
  done
  cd "$root"
  if [[ ${#failed[@]} -eq 0 ]]; then
    state_set conflicts ""
    return 0
  fi
  state_set conflicts "${failed[*]}"
  {
    echo
    echo "PATCH CONFLICTS on Chromium $tag (${#failed[@]} of $(patches | wc -l | tr -d ' ') patches):"
    printf '%s' "$report"
    cat <<EOF

To fix and resume:
  1. In $CHROMIUM_SRC resolve every conflict marker listed above and port the
     patches that did not apply, so the tree carries every patch's change.
     Leave nothing staged (git -C $CHROMIUM_SRC diff --cached --quiet).
  2. scripts/export_patches.sh   (rewrites every patch from the tree; a patch
     whose files moved needs its file list edited, see the script header)
  3. scripts/update_chromium.sh $tag   (resumes; already-applied patches are kept)
To give up instead: scripts/update_chromium.sh --rollback
EOF
  } | tee -a "$logfile" >&2
  exit 3
}

refresh_pgo() {
  say "refreshing the mac-arm PGO profile (build/args.official.gn)"
  (cd "$CHROMIUM_SRC" && python3 tools/update_pgo_profiles.py --target=mac-arm update \
    --gs-url-base=chromium-optimization-profiles/pgo_profiles) >> "$logfile" 2>&1 ||
    die "PGO profile update failed, see $logfile"
}

vm_answers() {
  ssh -F "$root/.local/vm/ssh_config" -o ConnectTimeout=5 -o BatchMode=yes "$vm_host" true >/dev/null 2>&1
}

run_vm_tests() {
  local results="$state_dir/tests.txt" any_failed=0 name cmd status start
  : > "$results"
  "$root/tests/host/build.sh" >> "$logfile" 2>&1 || die "test host build failed, see $logfile"
  while IFS='|' read -r name cmd; do
    say "VM: $name"
    status=0
    start="$(wc -l < "$logfile")"
    # shellcheck disable=SC2086
    env $cmd < /dev/null >> "$logfile" 2>&1 || status=$?
    tail -n +$((start + 1)) "$logfile" | grep -E '^(PASS|FAIL)  ' >> "$results" || true
    if [[ $status -eq 0 ]]; then echo "PASS  $name" >> "$results"; else echo "FAIL  $name (exit $status)" >> "$results"; any_failed=1; fi
  done <<EOF
host groups|$root/scripts/remote_test.sh tests/host/run_all.sh
soak 600 s|$root/scripts/remote_test.sh tests/host/run_all.sh soak
stock profile|$root/scripts/remote_test.sh tests/stock_profile/run.sh
stock profile, wrong key|WRONG_KEY=1 $root/scripts/remote_test.sh tests/stock_profile/run.sh
large profile|$root/scripts/remote_test.sh tests/large_profile/run.sh
EOF
  return $any_failed
}

releases_post() {
  python3 -I - "$1" <<'EOF'
import json, sys, urllib.parse, urllib.request
v = sys.argv[1]
url = ('https://chromereleases.googleblog.com/feeds/posts/default?alt=json&max-results=20&q='
       + urllib.parse.quote('"%s"' % v))
try:
    feed = json.load(urllib.request.urlopen(url, timeout=20))['feed']
except Exception:
    sys.exit(0)
best = None
for e in feed.get('entry', []):
    if v not in e.get('content', {}).get('$t', ''):
        continue
    link = next((l['href'] for l in e['link'] if l['rel'] == 'alternate'), None)
    title = e['title']['$t']
    if link and (best is None or ('Desktop' in title and 'Desktop' not in best[0])):
        best = (title, link)
if best:
    print('%s: %s' % best)
EOF
}

write_notes() {
  local tag="$1" post search check tests
  search="https://chromereleases.googleblog.com/search?q=$tag"
  post="$(releases_post "$tag" || true)"
  check="$(tail -n 1 "$state_dir/check.txt" 2>/dev/null || echo 'not run')"
  if [[ -s "$state_dir/tests.txt" ]]; then tests="$(sed 's/^/    /' "$state_dir/tests.txt")"
  else tests="    $(state_get tests)"; fi
  mkdir -p "$(dirname "$notes")"
  {
    echo "# arc-alive ArcCore.framework on Chromium $tag"
    echo
    echo "- Chromium: $tag (src \`$(src_head)\`)"
    echo "- Built: $(date '+%Y-%m-%d %H:%M %Z'), official configuration with PGO (\`build/args.official.gn\`)"
    echo "- Architecture: Apple Silicon (arm64) only; there is no x86_64 slice"
    echo "- Updated from: $(state_get from_tag) (src \`$(state_get from_sha)\`)"
    if [[ -n "$post" ]]; then echo "- Chrome Releases: $post"
    else echo "- Chrome Releases: no post mentions $tag; search: $search"; fi
    echo "- tests/check_framework.py: $check"
    echo "- VM tests:"
    echo
    echo "$tests"
    echo
    echo "## Chromium patches"
    echo
    for p in $(patches); do echo "- \`$(basename "$p")\`"; done
  } > "$notes"
  say "wrote $notes"
}

if [[ "$mode" == rollback ]]; then
  from_tag="$(state_get from_tag)"
  from_sha="$(state_get from_sha)"
  [[ -n "$from_tag" && -n "$from_sha" ]] || die "no recorded update to roll back ($state)"
  mkdir -p "$LOG_DIR"
  logfile="$LOG_DIR/update-rollback-$from_tag-$(date +%Y%m%d-%H%M%S).log"
  take_lock
  say "rolling back to Chromium $from_tag (src $from_sha)"
  revert_patches "$(state_get conflicts)"
  if [[ "$(src_head)" != "$from_sha" ]]; then sync_to "$from_sha"; fi
  set_file_tag "$from_tag"
  refresh_pgo
  from_repo="$(state_get from_repo_sha)"
  if [[ -n "$from_repo" ]] && ! git -C "$root" diff --quiet "$from_repo" -- chromium-patches; then
    say "note: chromium-patches/ changed since $from_repo; if they no longer fit $from_tag, restore them with"
    say "      git checkout $from_repo -- chromium-patches engine"
  fi
  state_set conflicts ""
  apply_patches "$from_tag"
  state_set complete "rolled back $(date '+%Y-%m-%d %H:%M')"
  state_set steps ""
  say "rolled back to Chromium $from_tag. Rebuild needed:"
  say "  ARC_ARGS=$build_args OUT_DIR=$build_out scripts/build.sh && OUT_DIR=$build_out scripts/package.sh"
  exit 0
fi

cur_tag="$(file_tag)"
cur_version="$(tree_version)"
cur_sha="$(src_head)"
say "current: CHROMIUM_TAG $cur_tag, chrome/VERSION $cur_version, src $cur_sha"
if [[ -n "$target_arg" ]]; then
  target="$target_arg"
elif [[ $restart -eq 0 && -n "$(state_get steps)" && -z "$(state_get complete)" && -n "$(state_get target)" ]]; then
  target="$(state_get target)"
  say "resuming the unfinished update to $target (pass a tag or --restart to change it)"
elif [[ $newest -eq 1 ]]; then
  target="$(newest_tag "$cur_version")"
  [[ -n "$target" ]] || die "could not list tags from origin"
else
  target="$(stable_version)" || die "could not read the Mac stable version from $stable_url"
  say "Chrome stable for Mac: $target"
fi
target_sha="$(tag_sha "$target")"
[[ -n "$target_sha" ]] || die "tag $target not found on origin"
say "target:  $target (src $target_sha)"

if [[ "$mode" == dry-run ]]; then
  echo "patches: $(patch_summary)"
  echo "package: out/dist is Chromium $(package_version)"
  if [[ -f "$state" ]]; then echo "state:   target $(state_get target), done: $(state_get steps)"; fi
  if [[ "$target" == "$cur_version" && "$target" == "$cur_tag" ]]; then
    echo "plan:    already on $target; would rebuild only if patches are missing or out/dist is not $target"
  else
    echo "plan:    revert patches, gclient sync to $target, runhooks, set CHROMIUM_TAG, apply patches (--3way fallback),"
    echo "         $([[ $config == official ]] && echo 'refresh PGO profile, ')$config build (JOBS=$JOBS, $build_out), package, check_framework,$([[ $vm -eq 1 ]] && echo ' VM tests,') release notes"
    echo "         (whether the patches apply to $target cannot be known without syncing)"
  fi
  exit 0
fi

vm_pending=0
if [[ $vm -eq 1 ]] && { [[ "$(state_get target)" != "$target" ]] || ! step_done "vm_$config"; }; then vm_pending=1; fi
if [[ $force -eq 0 && $vm_pending -eq 0 && "$target" == "$cur_version" && "$target" == "$cur_tag" &&
      "$(package_version)" == "$target" ]] && step_done "check_$config" && tree_patched; then
  say "already current: Chromium $target ($config), patches applied, $DIST_DIR packaged ($(state_get complete))"
  exit 0
fi

if [[ -f "$state" ]]; then
  st_target="$(state_get target)"
  if [[ "$st_target" != "$target" && -n "$(state_get steps)" && -z "$(state_get complete)" && $restart -eq 0 ]]; then
    die "an update to $st_target is unfinished (done: $(state_get steps)). Rerun with $st_target to resume, use --rollback, or pass --restart to discard it."
  fi
  if [[ "$st_target" != "$target" ]]; then
    mv "$state" "$state.prev"
  elif [[ $force -eq 1 ]]; then
    state_set steps ""
    state_set complete ""
  elif [[ -n "$(state_get complete)" ]]; then
    state_set complete ""
    tree_patched || unmark patches build_fast build_official package_fast package_official check_fast check_official
    [[ "$(package_version)" == "$target" ]] || unmark package_fast package_official check_fast check_official
  fi
fi
if [[ ! -f "$state" ]]; then
  state_set target "$target"
  state_set target_sha "$target_sha"
  state_set from_tag "$cur_tag"
  state_set from_version "$cur_version"
  state_set from_sha "$cur_sha"
  state_set from_repo_sha "$(git -C "$root" rev-parse HEAD)"
  state_set started "$(date '+%Y-%m-%d %H:%M:%S')"
  state_set steps ""
fi

mkdir -p "$LOG_DIR"
logfile="$LOG_DIR/update-$target-$(date +%Y%m%d-%H%M%S).log"
say "log: $logfile"
take_lock
export CHROMIUM_TAG="$target"

if ! step_done sync; then
  if [[ "$(src_head)" == "$target_sha" && "$(tree_version)" == "$target" && $force -eq 0 ]]; then
    say "src already at $target"
  else
    revert_patches
    sync_to "$target_sha"
  fi
  [[ "$(tree_version)" == "$target" ]] || die "after sync chrome/VERSION is $(tree_version), expected $target"
  mark_done sync
fi
if ! step_done env; then
  set_file_tag "$target"
  mark_done env
fi
if ! step_done patches; then
  apply_patches "$target"
  mark_done patches
fi
if [[ "$config" == official ]] && ! step_done pgo; then
  refresh_pgo
  mark_done pgo
fi
if ! step_done "build_$config"; then
  say "$config build (JOBS=$JOBS, $build_out), log: $logfile"
  ARC_ARGS="$build_args" OUT_DIR="$build_out" JOBS="$JOBS" \
    "$root/scripts/build.sh" >> "$logfile" 2>&1 || {
      grep -E 'error:|FAILED|ld:' "$logfile" | head -30 >&2 || true
      die "build failed, see $logfile; fix and rerun to resume"
    }
  mark_done "build_$config"
  unmark package_fast package_official check_fast check_official "vm_$config"
fi
if ! step_done "package_$config"; then
  OUT_DIR="$build_out" "$root/scripts/package.sh" >> "$logfile" 2>&1 || die "package failed, see $logfile"
  mark_done "package_$config"
fi
if ! step_done "check_$config"; then
  check_status=0
  python3 -B "$root/tests/check_framework.py" "$dist_fw" > "$state_dir/check.txt" 2>&1 || check_status=$?
  cat "$state_dir/check.txt" >> "$logfile"
  if [[ $check_status -ne 0 ]]; then
    grep '^FAIL' "$state_dir/check.txt" >&2 || true
    say "framework check failed ($(tail -n 1 "$state_dir/check.txt")); fix and rerun to resume"
    exit 4
  fi
  mark_done "check_$config"
fi
tests_failed=0
if [[ $vm -eq 1 ]] && ! step_done "vm_$config"; then
  if vm_answers; then
    if run_vm_tests; then
      state_set tests "passed"
      mark_done "vm_$config"
    else
      state_set tests "failed"
      tests_failed=1
    fi
  else
    : > "$state_dir/tests.txt"
    state_set tests "VM tests skipped (VM not running)"
    say "VM tests skipped (VM $vm_host not running)"
  fi
elif [[ $vm -eq 0 ]] && ! step_done "vm_$config"; then
  : > "$state_dir/tests.txt"
  state_set tests "VM tests not run (run with --vm)"
fi
write_notes "$target"
if [[ $tests_failed -eq 1 ]]; then
  say "VM tests failed, see $state_dir/tests.txt and $logfile"
  exit 4
fi
state_set complete "$(date '+%Y-%m-%d %H:%M:%S')"
say "Chromium $target: built, packaged and checked. Release notes: $notes"
