#!/bin/bash
# Waits until the test host's footprint passes a threshold, then saves a
# malloc_history call tree (the host must run with MallocStackLogging=lite).
# Usage (inside the test VM): tests/tools/heapsnap.sh <out file> [MB]
set -uo pipefail
out="$1"
limit="${2:-300}"
pattern="out/host/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost"
pid=""
until pid="$(pgrep -f "$pattern" | head -1)" && [[ -n "$pid" ]]; do sleep 1; done
while kill -0 "$pid" 2>/dev/null; do
  fp="$(vmmap -summary "$pid" 2>/dev/null | awk '/Physical footprint:/{print $3; exit}')"
  mb="${fp%M}"
  [[ "$fp" == *G ]] && mb=2000
  if [[ -n "$mb" ]] && (( ${mb%.*} >= limit )); then
    sleep 20
    malloc_history "$pid" -callTree -invert -ignoreThreads > "$out" 2>&1
    exit 0
  fi
  sleep 5
done
