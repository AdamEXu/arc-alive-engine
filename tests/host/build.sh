#!/bin/bash
# Builds out/host/ArcAliveTestHost.app against $DIST_DIR/ArcCore.framework
# (default out/dist)
# (run scripts/package.sh first).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
dist="${DIST_DIR:-$root/out/dist}"
app="$root/out/host/ArcAliveTestHost.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
cp "$here/Info.plist" "$app/Contents/Info.plist"
xcrun clang -fobjc-arc -fmodules -Wall -Werror -mmacosx-version-min=13.0 \
  -arch arm64 -I "$root/engine/api" -F "$dist" -framework ArcCore \
  -framework AppKit -framework CoreLocation -o "$app/Contents/MacOS/ArcAliveTestHost" "$here"/*.m
ditto "$dist/ArcCore.framework" "$app/Contents/Frameworks/ArcCore.framework"
flow="$app/Contents/Resources/flow"
mkdir -p "$flow"
(cd "$here/flow_server" &&
  GOCACHE="$root/out/host/go-cache" GOOS=darwin GOARCH=arm64 \
    go build -o "$flow/flow_server" main.go)
chromium="${ARC_CHROMIUM_SRC:-${CHROMIUM_SRC:-/Volumes/T9/chromium/src}}"
cp "$chromium/out/Release/quic_server" "$flow/quic_server"
video="$root/out/host/flow_video.webm"
if [[ ! -f "$video" ]]; then
  ffmpeg -loglevel error -f lavfi -i "testsrc2=size=640x360:rate=30,noise=alls=30:allf=t" \
    -t 24 -c:v libvpx -deadline realtime -cpu-used 8 -b:v 6M -minrate 6M -maxrate 6M \
    -bufsize 3M -an "$video"
fi
cp "$video" "$flow/flow_video.webm"
codesign --force --sign - "$app"
echo "built $app"
