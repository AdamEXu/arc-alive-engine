#!/bin/bash
# Launches the test host, loads a URL, saves screenshots and quits.
# Usage: tests/host/run.sh [url]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/host"
url="${1:-https://example.com}"
profile="$out/profile"
mkdir -p "$profile"
"$out/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost" \
  --use-mock-keychain --enable-logging=stderr --v=0 \
  --host-profile-path="$profile" --host-url="$url" \
  --host-screenshot="$out/screenshot.png" --host-quit-after=8 \
  2>&1 | tee "$out/run.log"
