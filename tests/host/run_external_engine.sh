#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/out/host"
source_app="$out/ArcAliveTestHost.app"
app="$out/ArcAliveExternalHost.app"
store="$out/external-engine-store"
framework="$store/ArcCore.framework"

[[ -d "$source_app" ]] || { echo "error: build tests/host first" >&2; exit 2; }
rm -rf "$app" "$store"
ditto "$source_app" "$app"
mkdir -p "$store"
mv "$app/Contents/Frameworks/ArcCore.framework" "$framework"
ln -s "$framework" "$app/Contents/Frameworks/ArcCore.framework"
codesign --force --sign - "$app" >/dev/null 2>&1

HOST_APP="$app" "$here/run.sh" "${1:-https://example.com}" "${2:-web_contents}"
status=$?

log="$out/run.log"
check() {
  if grep -q -- "$1" "$log"; then
    echo "ok    external engine helper: $2"
  else
    echo "FAIL  external engine helper: $2"
    status=1
  fi
}
check '--type=renderer' 'renderer'
check '--type=gpu-process' 'GPU'
check 'network.mojom.NetworkService' 'network'
check 'storage.mojom.StorageService' 'utility'
exit $status
