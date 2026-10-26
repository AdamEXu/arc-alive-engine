#!/bin/bash
# Samples the test host's main process every few seconds while a test runs
# and, when its resident size jumps, saves vmmap snapshots from before and
# after the jump, so the regions that grew can be compared.
# Usage (inside the test VM): tests/tools/memwatch.sh <out dir> [jump MB]
set -uo pipefail
out="$1"
jump_mb="${2:-60}"
mkdir -p "$out"
pattern="out/host/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost"
pid=""
until pid="$(pgrep -f "$pattern" | head -1)" && [[ -n "$pid" ]]; do sleep 1; done
echo "watching $pid" > "$out/watch.log"
last_rss=0
vmmap -summary "$pid" > "$out/before.txt" 2>/dev/null
vmmap "$pid" > "$out/before-full.txt" 2>/dev/null
n=0
while kill -0 "$pid" 2>/dev/null; do
  rss=$(( $(ps -o rss= -p "$pid" 2>/dev/null || echo 0) / 1024 ))
  fp="$(vmmap -summary "$pid" 2>/dev/null | awk '/Physical footprint:/{print $3; exit}')"
  echo "$(date +%s) rss=${rss}MB footprint=$fp" >> "$out/watch.log"
  if (( last_rss > 0 && rss - last_rss >= jump_mb && n < 3 )); then
    n=$((n + 1))
    vmmap -summary "$pid" > "$out/jump$n.txt" 2>/dev/null
    vmmap "$pid" > "$out/jump$n-full.txt" 2>/dev/null
    lsof -p "$pid" > "$out/jump$n-lsof.txt" 2>/dev/null
    echo "jump $n: $last_rss -> $rss MB" >> "$out/watch.log"
  else
    cp "$out/before.txt" "$out/previous.txt" 2>/dev/null
    vmmap -summary "$pid" > "$out/before.txt" 2>/dev/null
  fi
  last_rss=$rss
  sleep 5
done
