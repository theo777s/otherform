#!/bin/zsh
set -eu
ROOT=${0:A:h}
export TMPDIR="$ROOT/build/tmp/"
mkdir -p "$TMPDIR" "$ROOT/build/module-cache"
swiftc -swift-version 5 -O -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx26.0 \
  "$ROOT/Sources/OutputHistory.swift" \
  "$ROOT/Sources/Updater.swift" \
  "$ROOT/Sources/Engine.swift" \
  "$ROOT/Sources/DataEngine.swift" \
  "$ROOT/Sources/DocumentEngine.swift" \
  "$ROOT/Sources/MediaEngine.swift" \
  "$ROOT/Sources/LinkDownloader.swift" \
  "$ROOT/tests/Integration.swift" \
  -o "$ROOT/build/integration-tests"
OTHERFORM_TOOLS="$ROOT/dist/Otherform.app/Contents/Resources/tools" "$ROOT/build/integration-tests"

# Exercise the real queue model without launching the app or its updater.
cd "$ROOT"
swiftc -swift-version 5 -module-cache-path "$ROOT/build/module-cache" -target arm64-apple-macosx26.0 \
  Sources/{OutputHistory,Updater,Engine,DataEngine,DocumentEngine,MediaEngine}.swift \
  Sources/{DependencyManager,LinkDownloader,TablerIcon,ClearPoof,AppState,FileTileView,LogoPulse,MainView,WindowController}.swift \
  tests/Queue.swift -o build/queue-tests
OTHERFORM_TOOLS="$ROOT/dist/Otherform.app/Contents/Resources/tools" "$ROOT/build/queue-tests"
