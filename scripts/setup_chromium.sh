#!/bin/bash
# Links //arc to engine/ and applies chromium-patches/ to the Chromium
# checkout. Safe to run repeatedly; already-applied patches are skipped.
set -euo pipefail
source "$(dirname "$0")/env.sh"

cd "$CHROMIUM_SRC"
version="$(sed -n 's/^MAJOR=//p;s/^MINOR=//p;s/^BUILD=//p;s/^PATCH=//p' chrome/VERSION | paste -sd. -)"
if [[ "$version" != "$CHROMIUM_TAG" ]]; then
  echo "error: $CHROMIUM_SRC is Chromium $version, expected $CHROMIUM_TAG" >&2
  exit 1
fi

if [[ -L arc ]]; then
  [[ "$(readlink arc)" == "$ARC_ALIVE_ROOT/engine" ]] || ln -sfn "$ARC_ALIVE_ROOT/engine" arc
elif [[ -e arc ]]; then
  echo "error: $CHROMIUM_SRC/arc exists and is not a symlink" >&2
  exit 1
else
  ln -s "$ARC_ALIVE_ROOT/engine" arc
fi

for patch in "$ARC_ALIVE_ROOT"/chromium-patches/*.patch; do
  name="$(basename "$patch")"
  if git apply --reverse --check "$patch" 2>/dev/null; then
    echo "already applied: $name"
  else
    git apply --check "$patch"
    git apply "$patch"
    echo "applied: $name"
  fi
done
