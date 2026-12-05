#!/bin/bash
# Runs every host scenario group with tests/host/run.sh and keeps each log in
# tests/host/results/<group>-run.log. Usage: tests/host/run_all.sh [group...]
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
groups=("$@")
if [[ ${#groups[@]} -eq 0 ]]; then
  groups=(lifecycle,import web_contents wc_core input browser devtools
          downloads,history,profile_data,bookmarks download_popup save_page autocomplete
          extensions,toolbar_idle toolbar_idle
          media translate capture external_protocol wc_misc notifications
          passwords app_services background little_arc_close key_handoff,arc_scheme boosts native_windows,file_chooser content_scripts
          shared_connection ext_tabs idle idle_ext soak_short widevine ax_ranges ax_boot
          restore_load reopen_single_pane session_restore pointer_lock zoom_change sized_popups crx_open mv2 bundled_ubo)
fi
mkdir -p "$here/results"
summary=()
any_failed=0
for group in "${groups[@]}"; do
  name="${group//,/_}"
  if [[ "$group" == bundled_ubo ]]; then
    "$here/run_bundled.sh" > "$here/results/$name-check.txt" 2>&1
    status=$?
  else
    "$here/run.sh" https://example.com "$group" > "$here/results/$name-check.txt" 2>&1
    status=$?
    cp "$root/out/host/run.log" "$here/results/$name-run.log"
  fi
  counts="$(grep 'host checks' "$here/results/$name-check.txt" | tail -n 1)"
  [[ $status -eq 0 ]] || any_failed=1
  summary+=("$([[ $status -eq 0 ]] && echo PASS || echo FAIL)  $group: $counts")
done
printf '%s\n' "${summary[@]}"
exit $any_failed
