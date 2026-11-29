#!/bin/bash
# Rewrites each patch in chromium-patches/ from the current Chromium working
# tree, keeping the file list the patch already has (files in submodules such
# as net/third_party/quiche/src included). To add a file, list it in
# a patch first (a stub hunk is enough) or create a new patch with git diff.
set -euo pipefail
source "$(dirname "$0")/env.sh"

cd "$CHROMIUM_SRC"
for patch in "$ARC_ALIVE_ROOT"/chromium-patches/*.patch; do
  files=()
  while read -r file; do
    files+=("$file")
  done < <(sed -n 's|^+++ b/||p' "$patch")
  : > "$patch"
  for file in "${files[@]}"; do
    repo="$(git -C "$(dirname "$file")" rev-parse --show-toplevel)"
    prefix="${repo#"$CHROMIUM_SRC"}"
    prefix="${prefix#/}${prefix:+/}"
    git -C "$repo" diff --src-prefix="a/$prefix" --dst-prefix="b/$prefix" \
      -- "$CHROMIUM_SRC/$file" >> "$patch"
  done
  echo "exported: $(basename "$patch") (${#files[@]} files)"
done
