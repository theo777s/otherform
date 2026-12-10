#!/bin/zsh
set -eu
ROOT=${0:A:h:h}
export TMPDIR="$ROOT/build/tmp/"
mkdir -p "$TMPDIR" "$ROOT/build/module-cache" "$ROOT/build/Otherform.iconset" "$ROOT/build/Otherform-Dark.iconset"
LIGHT_SRC="$ROOT/Assets/IconExports/otherform-iOS-Default-1024@1x.png"
DARK_SRC="$ROOT/Assets/IconExports/otherform-iOS-Dark-1024@1x.png"
swift -module-cache-path "$ROOT/build/module-cache" "$ROOT/Sources/Icon.swift" "$ROOT/build/Otherform.iconset" "$LIGHT_SRC"
python3 "$ROOT/scripts/package_icon.py" "$ROOT/build/Otherform.iconset" "$ROOT/Assets/AppIcon.icns"
if [[ -f "$DARK_SRC" ]]; then
  swift -module-cache-path "$ROOT/build/module-cache" "$ROOT/Sources/Icon.swift" "$ROOT/build/Otherform-Dark.iconset" "$DARK_SRC"
  python3 "$ROOT/scripts/package_icon.py" "$ROOT/build/Otherform-Dark.iconset" "$ROOT/Assets/AppIcon-Dark.icns"
fi
