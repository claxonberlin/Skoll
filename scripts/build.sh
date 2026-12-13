#!/bin/bash
# Builds Skoll with SwiftPM and wraps the binary in an ad-hoc signed .app bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Skoll"
APP="build/Skoll.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Skoll"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Skoll's own pages (skoll://…).
rsync -a --exclude ".DS_Store" Sources/Skoll/Pages/ "$APP/Contents/Resources/Pages/"
# SwiftPM resource bundles (e.g. the public suffix list used by the filter converter).
for bundle in "$BIN_DIR"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
codesign --force --sign - "$APP" >/dev/null
echo "$PWD/$APP"
