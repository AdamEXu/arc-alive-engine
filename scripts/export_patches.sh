#!/bin/bash
# Rewrites each patch in chromium-patches/ from the current Chromium working
# tree, keeping the file list the patch already has. To add a file, list it in
# a patch first (a stub hunk is enough) or create a new patch with git diff.
set -euo pipefail
source "$(dirname "$0")/env.sh"

cd "$CHROMIUM_SRC"
for patch in "$ARC_ALIVE_ROOT"/chromium-patches/*.patch; do
  files=()
  while read -r file; do
    files+=("$file")
  done < <(sed -n 's|^+++ b/||p' "$patch")
  git diff -- "${files[@]}" > "$patch"
  echo "exported: $(basename "$patch") (${#files[@]} files)"
done
