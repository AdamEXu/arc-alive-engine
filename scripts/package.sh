#!/bin/bash
# Copies the built ArcCore.framework to DIST_DIR (default out/dist) and
# code-signs it inside out.
# Signs ad-hoc without the hardened runtime unless ARC_SIGN_IDENTITY is set
# (ad-hoc code has no Team ID, so library validation would reject it).
set -euo pipefail
source "$(dirname "$0")/env.sh"

src="$CHROMIUM_SRC/$OUT_DIR/ArcCore.framework"
dist="$DIST_DIR"
fw="$dist/ArcCore.framework"
identity="${ARC_SIGN_IDENTITY:--}"
sign_opts=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
  sign_opts+=(--options runtime --timestamp)
fi
ent="$ARC_ALIVE_ROOT/build/entitlements"

mkdir -p "$dist"
rm -rf "$fw"
ditto "$src" "$fw"

plist="$fw/Versions/A/Resources/Info.plist"
if /usr/libexec/PlistBuddy -c 'Print :ArcAliveExternalFramework' "$plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c 'Set :ArcAliveExternalFramework true' "$plist"
else
  /usr/libexec/PlistBuddy -c 'Add :ArcAliveExternalFramework bool true' "$plist"
fi

# Merge the x86_64 build (OUT_DIR_X64) into universal binaries when present.
src_x64="$CHROMIUM_SRC/${OUT_DIR_X64:-out/Release_x64}/ArcCore.framework"
if [[ -d "$src_x64" ]]; then
  while IFS= read -r -d '' file; do
    rel="${file#"$fw"/}"
    if file -b "$file" | grep -q 'Mach-O' && [[ -f "$src_x64/$rel" ]]; then
      lipo -create "$file" "$src_x64/$rel" -output "$file.universal"
      mv "$file.universal" "$file"
    fi
  done < <(find "$fw/Versions/A" -type f -print0)
  echo "merged x86_64 slices from $src_x64"
else
  echo "warning: no x86_64 build at $src_x64; packaging arm64 only" >&2
fi

versions="$fw/Versions/A"
# Local symbols are about 170 MB of __LINKEDIT that the system maps and pages
# in; exported symbols stay. ARC_NO_STRIP=1 keeps them for symbolized samples.
if [[ -z "${ARC_NO_STRIP:-}" ]]; then
  xcrun strip -x "$versions/ArcCore" 2>/dev/null
fi
for lib in "$versions"/Libraries/*.dylib; do
  codesign "${sign_opts[@]}" "$lib"
done
for tool in app_mode_loader chrome_crashpad_handler web_app_shortcut_copier; do
  [[ -f "$versions/Helpers/$tool" ]] && codesign "${sign_opts[@]}" "$versions/Helpers/$tool"
done
for helper in "$versions"/Helpers/*.app; do
  name="$(basename "$helper" .app)"
  case "$name" in
    *"(Renderer)"|*"(GPU)"|*"(Aperitif Renderer)"|*"(Aperitif GPU)")
      codesign "${sign_opts[@]}" --entitlements "$ent/helper-jit.plist" "$helper" ;;
    *"(Alerts)"|*"(Aperitif Alerts)")
      codesign "${sign_opts[@]}" "$helper" ;;
    *)
      codesign "${sign_opts[@]}" --entitlements "$ent/helper.plist" "$helper" ;;
  esac
done
codesign "${sign_opts[@]}" "$fw"
codesign --verify --deep --strict "$fw"
echo "packaged $fw"
