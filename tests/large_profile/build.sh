#!/bin/bash
# Builds out/large_profile/LargeProfileHost.app against out/dist/ArcCore.framework.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
dist="$root/out/dist"
app="$root/out/large_profile/LargeProfileHost.app"

if [[ -e "$app" ]]; then /usr/bin/trash "$app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
sed -e 's/ArcAliveTestHost/LargeProfileHost/g' \
    -e 's/net.arc-alive.TestHost/net.arc-alive.LargeProfileHost/' \
    -e 's/<string>HostApplication</<string>LPApplication</' \
    "$root/tests/host/Info.plist" > "$app/Contents/Info.plist"
xcrun clang -fobjc-arc -fmodules -Wall -Werror -mmacosx-version-min=13.0 \
  -arch arm64 -I "$root/engine/api" -F "$dist" -framework ArcCore \
  -framework AppKit -o "$app/Contents/MacOS/LargeProfileHost" "$here/host.m"
ditto "$dist/ArcCore.framework" "$app/Contents/Frameworks/ArcCore.framework"
codesign --force --sign - "$app"
echo "built $app"
