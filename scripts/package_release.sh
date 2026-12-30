#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/ScreenRecordingScribe.app"

/bin/zsh "$ROOT/scripts/build_app.sh"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="$ROOT/dist/ScreenRecordingScribe-$VERSION-macos-arm64.zip"

rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP" > "$ZIP.sha256"

echo "Built $ZIP"
echo "Checksum: $ZIP.sha256"
