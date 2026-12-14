#!/bin/zsh
set -eu
ROOT=${0:A:h}
export TMPDIR="$ROOT/build/tmp/"
mkdir -p "$TMPDIR" "$ROOT/build/module-cache"
APP="$ROOT/dist/Otherform.app"
"$ROOT/scripts/build_icon.sh"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/tools" "$APP/Contents/PlugIns/OtherformFinder.appex/Contents/MacOS"
python3 "$ROOT/scripts/package.py"
resources="$APP/Contents/Resources"
rm -f "$resources/default.metallib" "$resources/Ripple.metal"
if xcrun -sdk macosx metal --version >/dev/null 2>&1; then
  xcrun -sdk macosx metal -O -mmacosx-version-min=26.0 -c "$ROOT/Sources/Ripple.metal" -o "$TMPDIR/Ripple.air"
  xcrun -sdk macosx metallib "$TMPDIR/Ripple.air" -o "$resources/default.metallib"
else
  # LogoPulse and FormatFlow compile the bundled source on machines without a prebuilt library.
  cp "$ROOT/Sources/Ripple.metal" "$resources/"
fi
ENGINE_SRCS=(
  "$ROOT/Sources/Engine.swift"
  "$ROOT/Sources/DataEngine.swift"
  "$ROOT/Sources/DocumentEngine.swift"
  "$ROOT/Sources/MediaEngine.swift"
)
APP_SRCS=(
  "$ROOT/Sources/OutputHistory.swift"
  "$ROOT/Sources/Updater.swift"
  "$ROOT/Sources/DependencyManager.swift"
  "$ROOT/Sources/LinkDownloader.swift"
  "$ROOT/Sources/ShortcutsIntents.swift"
  "$ROOT/Sources/TablerIcon.swift"
  "$ROOT/Sources/ClearPoof.swift"
  "$ROOT/Sources/AppState.swift"
  "$ROOT/Sources/FileTileView.swift"
  "$ROOT/Sources/LogoPulse.swift"
  "$ROOT/Sources/MainView.swift"
  "$ROOT/Sources/WindowController.swift"
  "$ROOT/Sources/App.swift"
)
swiftc -swift-version 5 -O -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx26.0 \
  "${ENGINE_SRCS[@]}" "${APP_SRCS[@]}" \
  -o "$APP/Contents/MacOS/Otherform"
cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
if [[ -f "$ROOT/Assets/Logo/otherform-word-box.svg" ]]; then
  cp "$ROOT/Assets/Logo/otherform-word-box.svg" "$APP/Contents/Resources/otherform-word-box.svg"
fi
if [[ -f "$ROOT/Assets/AppIcon-Dark.icns" ]]; then
  cp "$ROOT/Assets/AppIcon-Dark.icns" "$APP/Contents/Resources/AppIcon-Dark.icns"
fi
if [[ -d "$ROOT/Assets/AppIcon.icon" ]] && xcrun --find actool >/dev/null 2>&1; then
  xcrun actool "$ROOT/Assets/AppIcon.icon" \
    --compile "$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$TMPDIR/assetcatalog.plist"
  ls -lh "$APP/Contents/Resources/Assets.car"
fi
EXT="$APP/Contents/PlugIns/OtherformFinder.appex"
swiftc -swift-version 5 -O -module-name OtherformFinder -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx26.0 \
  "${ENGINE_SRCS[@]}" "$ROOT/Sources/FinderExtension.swift" \
  -o "$EXT/Contents/MacOS/OtherformFinder"
/usr/bin/codesign --force --sign - --entitlements "$ROOT/Finder.entitlements" "$EXT"
python3 "$ROOT/scripts/bundle_tools.py"
/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
echo "Built $APP"
