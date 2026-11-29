#!/bin/bash
# Returns the Chromium checkout to pristine: reverts every file touched by
# chromium-patches/ and removes the //arc symlink. Build outputs are kept.
set -euo pipefail
source "$(dirname "$0")/env.sh"

cd "$CHROMIUM_SRC"
for patch in "$ARC_ALIVE_ROOT"/chromium-patches/*.patch; do
  git apply --numstat "$patch" | cut -f3 | while read -r file; do
    repo="$(git -C "$(dirname "$file")" rev-parse --show-toplevel)"
    git -C "$repo" checkout -- "$CHROMIUM_SRC/$file"
  done
done
if [[ -L arc ]]; then
  rm arc
fi
git status --short --untracked-files=no --ignore-submodules=all
