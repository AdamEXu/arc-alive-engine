#!/bin/bash
# Builds out/host/ArcAliveTestHost.app against out/dist/ArcCore.framework
# (run scripts/package.sh first).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
dist="$root/out/dist"
app="$root/out/host/ArcAliveTestHost.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
cp "$here/Info.plist" "$app/Contents/Info.plist"
xcrun clang -fobjc-arc -fmodules -Wall -Werror -mmacosx-version-min=13.0 \
  -arch arm64 -I "$root/engine/api" -F "$dist" -framework ArcCore \
  -framework AppKit -framework CoreLocation -o "$app/Contents/MacOS/ArcAliveTestHost" "$here"/*.m
ditto "$dist/ArcCore.framework" "$app/Contents/Frameworks/ArcCore.framework"
codesign --force --sign - "$app"
echo "built $app"
