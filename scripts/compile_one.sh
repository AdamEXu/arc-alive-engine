#!/bin/bash
# Compiles one engine source file with the flags of the arc_core target,
# writing the object to ${TMPDIR:-/tmp}/arc-compile/ instead of the build directory, so
# several sources can be checked in parallel with a full build running.
# Usage: scripts/compile_one.sh engine/core/<file>.mm
set -euo pipefail
source "$(dirname "$0")/env.sh"
src="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
rel="${src#"$ARC_ALIVE_ROOT/engine/"}"
name="$(basename "$rel")"
cache="$ARC_ALIVE_ROOT/out/logs/arc_core_compile_cmd.txt"
cd "$CHROMIUM_SRC/$OUT_DIR"
if [[ ! -s "$cache" || build.ninja -nt "$cache" ]]; then
  mkdir -p "$(dirname "$cache")"
  siso query commands -C . obj/arc/arc_core/arc_browser.o 2>/dev/null | tail -1 > "$cache"
fi
compile_tmp="${TMPDIR:-/tmp}/arc-compile"
mkdir -p "$compile_tmp"
cmd="$(cat "$cache")"
cmd="${cmd//-MMD -MF obj\/arc\/arc_core\/arc_browser.o.d/}"
cmd="${cmd//..\/..\/arc\/core\/arc_browser.mm/../../arc/$rel}"
cmd="${cmd//obj\/arc\/arc_core\/arc_browser.o/$compile_tmp/${name%.*}.o}"
eval "$cmd"
echo "compiled $rel"
