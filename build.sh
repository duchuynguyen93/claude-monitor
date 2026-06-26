#!/bin/bash
# Build ClaudeMonitor.app, ad-hoc sign, and (optionally) package a .dmg
set -e
cd "$(dirname "$0")"

APP="ClaudeMonitor.app"
BIN="$APP/Contents/MacOS/ClaudeMonitor"

echo "▸ Cleaning…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "▸ Writing Info.plist…"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ClaudeMonitor</string>
  <key>CFBundleDisplayName</key><string>Claude Monitor</string>
  <key>CFBundleIdentifier</key><string>com.duchuynguyen93.claudemonitor</string>
  <key>CFBundleVersion</key><string>2.0</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleExecutable</key><string>ClaudeMonitor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST

echo "▸ Compiling (release)…"
swiftc -O src/main.swift -o "$BIN" \
  -framework AppKit -framework SwiftUI -framework Combine -framework ServiceManagement

echo "▸ Ad-hoc code signing…"
codesign --force --deep --sign - "$APP"

echo "▸ Done: $APP"

if [ "$1" = "dmg" ]; then
  echo "▸ Building DMG…"
  rm -rf dist && mkdir -p dist/stage
  cp -R "$APP" dist/stage/
  ln -s /Applications dist/stage/Applications
  hdiutil create -volname "Claude Monitor" -srcfolder dist/stage \
    -ov -format UDZO dist/ClaudeMonitor.dmg >/dev/null
  rm -rf dist/stage
  echo "▸ DMG: dist/ClaudeMonitor.dmg"
fi
