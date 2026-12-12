#!/bin/zsh
set -eu
ROOT=${0:A:h}
export TMPDIR="$ROOT/build/tmp/"
mkdir -p "$TMPDIR" "$ROOT/build/module-cache"
swiftc -swift-version 5 -O -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx14.0 \
  "$ROOT/Sources/Updater.swift" \
  "$ROOT/Sources/Engine.swift" \
  "$ROOT/Sources/DataEngine.swift" \
  "$ROOT/Sources/DocumentEngine.swift" \
  "$ROOT/Sources/MediaEngine.swift" \
  "$ROOT/tests/Integration.swift" \
  -o "$ROOT/build/integration-tests"
OTHERFORM_TOOLS="$ROOT/dist/Otherform.app/Contents/Resources/tools" "$ROOT/build/integration-tests"
