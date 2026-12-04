#!/bin/bash
# Runs the browse_idle group in the test VM with the allocator diagnostic and
# memwatch.sh until the host's footprint passes a limit, keeping each run's
# log in out/hunt/. Usage (on the build Mac): tests/tools/hunt_memory.sh
# [runs] [first run number] [limit MB]
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
ssh_cfg=(-F .local/vm/ssh_config)
mkdir -p out/hunt
limit="${3:-300}"
for i in $(seq "${2:-1}" "${1:-6}"); do
  timeout 15 ssh "${ssh_cfg[@]}" alive-lab true || { echo "VM unreachable"; exit 1; }
  chromium="${ARC_CHROMIUM_SRC:-${CHROMIUM_SRC:-/Volumes/T9/chromium/src}}"
  ls "$chromium" >/dev/null 2>&1 || { echo "T9 unavailable"; exit 1; }
  scripts/remote_test.sh true >/dev/null 2>&1
  ssh "${ssh_cfg[@]}" alive-lab 'cd /Volumes/Work/arc-alive && (trash /Volumes/Work/memwatch 2>/dev/null; true) && nohup tests/tools/memwatch.sh /Volumes/Work/memwatch 60 >/dev/null 2>&1 &'
  HOST_ARGS="--arc-alive-allocator-dumps=4 --browse-idle-seconds=120 ${HUNT_EXTRA_ARGS:-}" HOST_TIMEOUT=1500 \
    scripts/remote_test.sh tests/host/run_all.sh browse_idle 2>&1 | grep -v "rsync("
  cp tests/host/results/browse_idle-run.log "out/hunt/run$i.log"
  ssh "${ssh_cfg[@]}" alive-lab 'cat /Volumes/Work/memwatch/watch.log' > "out/hunt/watch$i.log"
  peak=$(sed -n 's/.*footprint=\([0-9.]*\)M.*/\1/p' "out/hunt/watch$i.log" | sort -n | tail -1)
  echo "run $i peak footprint ${peak:-?}M"
  if [[ -n "$peak" && ${peak%.*} -ge $limit ]]; then echo "REPRODUCED in run $i"; break; fi
done
