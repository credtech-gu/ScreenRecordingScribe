#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/ScreenRecordingScribe.app"
SCRATCH="${TMPDIR:-/private/tmp}/screenscribe-build"
CACHE="${TMPDIR:-/private/tmp}/screenscribe-swift-cache"

rm -rf "$APP"
mkdir -p "$ROOT/dist"

HOME="${TMPDIR:-/private/tmp}/screenscribe-home" \
CLANG_MODULE_CACHE_PATH="$CACHE" \
SWIFT_MODULECACHE_PATH="$CACHE" \
SWIFTPM_MODULECACHE_OVERRIDE="$CACHE" \
TMPDIR="${TMPDIR:-/private/tmp}" \
xcrun swift build \
  --package-path "$ROOT/package/ScreenScribe" \
  --product ScreenRecordingScribe \
  --configuration release \
  --scratch-path "$SCRATCH" \
  --cache-path "$CACHE" \
  --config-path "$CACHE/config" \
  --security-path "$CACHE/security" \
  --manifest-cache none \
  --disable-sandbox \
  --triple arm64-apple-macosx26.0

BIN="$SCRATCH/arm64-apple-macosx/release/ScreenRecordingScribe"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ScreenRecordingScribe"
cp "$ROOT/package/ScreenScribe/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || true
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>ScreenRecordingScribe</string>
  <key>CFBundleExecutable</key><string>ScreenRecordingScribe</string>
  <key>CFBundleIdentifier</key><string>se.credtech.screenscribe</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>ScreenRecordingScribe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
