#!/bin/zsh
set -eu
ROOT=${0:A:h:h}
APP="${1:-$ROOT/dist/Otherform.app}"
OUT_DMG="${2:-$ROOT/Otherform-2.0-arm64.dmg}"
STAGE="$ROOT/build/dmg-stage"
RW_DMG="$ROOT/build/Otherform-rw.dmg"
VOL_NAME="Otherform"

if [[ ! -d "$APP" ]]; then
  echo "Missing app bundle at $APP" >&2
  exit 1
fi

rm -rf "$STAGE" "$RW_DMG" "$OUT_DMG"
mkdir -p "$STAGE/.background" "$ROOT/build/module-cache"

# Render 2x Retina vertical stippled orange-fade DMG background
swift -module-cache-path "$ROOT/build/module-cache" \
  "$ROOT/scripts/render_dmg_bg.swift" \
  "$STAGE/.background/background.png" \
  "$ROOT/Assets/Logo/otherform-word-box.svg"

# Copy sanitized app bundle (strip any local build manifests/receipts)
cp -R "$APP" "$STAGE/Otherform.app"
rm -f "$STAGE/Otherform.app/Contents/Resources/tool-manifest.json"
find "$STAGE/Otherform.app/Contents/Resources/Licenses" -name "INSTALL_RECEIPT.json" -delete 2>/dev/null || true
/usr/bin/codesign --force --sign - --entitlements "$ROOT/Finder.entitlements" "$STAGE/Otherform.app/Contents/PlugIns/OtherformFinder.appex"
/usr/bin/codesign --force --sign - "$STAGE/Otherform.app"

ln -s /Applications "$STAGE/Applications"

# Create writable DMG
hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$RW_DMG" >/dev/null

# Attach writable DMG and style vertical Finder window (380x560)
MOUNT_OUT=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")
DEVICE=$(echo "$MOUNT_OUT" | awk '/\/Volumes\//{print $1; exit}')
MOUNT_POINT=$(echo "$MOUNT_OUT" | sed -n 's/.*\(\/Volumes\/.*\)/\1/p' | head -n 1)

if [[ -n "${MOUNT_POINT:-}" && -d "$MOUNT_POINT" ]]; then
  osascript <<EOF || true
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {240, 120, 620, 680}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 88
    set text size of viewOptions to 12
    set background picture of viewOptions to file ".background:background.png"
    set position of item "Otherform.app" of container window to {190, 195}
    set position of item "Applications" of container window to {190, 425}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
  sync
  hdiutil detach "$DEVICE" -quiet || hdiutil detach "$DEVICE" -force -quiet
fi

# Convert to compressed read-only DMG
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT_DMG" >/dev/null
rm -rf "$STAGE" "$RW_DMG"
echo "Created $OUT_DMG"
