#!/bin/bash
# Build ClaudeMonitor.app, ad-hoc sign, and (optionally) package a .dmg
set -e
cd "$(dirname "$0")"

APP="ClaudeMonitor.app"
BIN="$APP/Contents/MacOS/ClaudeMonitor"
VERSION="2.6.1"
# Deployment target. Without an explicit -target, swiftc bakes in the *build
# machine's* OS version, which locks the binary to that release and newer.
DEPLOYMENT_TARGET="14.0"

echo "▸ Cleaning…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

[ -f assets/AppIcon.icns ] || ./scripts/make-icon.sh
# Must be in place before codesign, or the signature won't cover it.
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Writing Info.plist…"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ClaudeMonitor</string>
  <key>CFBundleDisplayName</key><string>Claude Monitor</string>
  <key>CFBundleIdentifier</key><string>com.duchuynguyen93.claudemonitor</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleExecutable</key><string>ClaudeMonitor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>${DEPLOYMENT_TARGET}</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST

echo "▸ Compiling universal binary (release, macOS ${DEPLOYMENT_TARGET}+)…"
TMPDIR_BUILD=$(mktemp -d)
MNT="$TMPDIR_BUILD/mnt"
cleanup() {
  [ -d "$MNT" ] && hdiutil detach "$MNT" -force >/dev/null 2>&1 || true  # usually already detached
  rm -rf "$TMPDIR_BUILD"
}
trap cleanup EXIT
ARCHS="arm64 x86_64"
PIDS=()
for ARCH in $ARCHS; do
  echo "  · $ARCH"
  swiftc -O -swift-version 5 \
    -target "${ARCH}-apple-macos${DEPLOYMENT_TARGET}" \
    src/main.swift -o "$TMPDIR_BUILD/ClaudeMonitor-$ARCH" \
    -framework AppKit -framework SwiftUI -framework Combine -framework ServiceManagement &
  PIDS+=($!)
done
# `set -e` does not see background jobs: wait on each PID, a bare `wait` returns 0.
FAILED=0
for PID in "${PIDS[@]}"; do
  wait "$PID" || FAILED=1
done
if [ "$FAILED" -ne 0 ]; then
  echo "✗ Compilation failed" >&2
  exit 1
fi
lipo -create -output "$BIN" \
  "$TMPDIR_BUILD/ClaudeMonitor-arm64" "$TMPDIR_BUILD/ClaudeMonitor-x86_64"

echo "▸ Ad-hoc code signing…"
codesign --force --sign - "$APP"

echo "▸ Done: $APP"

if [ "$1" = "dmg" ]; then
  echo "▸ Building DMG…"
  rm -rf dist && mkdir -p dist/stage
  cp -R "$APP" dist/stage/
  ln -s /Applications dist/stage/Applications
  # A custom volume icon needs a flag on the mounted volume's root, so go through
  # a writable image; if any step fails, fall back to a plain DMG.
  cp assets/AppIcon.icns dist/stage/.VolumeIcon.icns
  RW="$TMPDIR_BUILD/rw.dmg"
  if ! { mkdir "$MNT" &&
         hdiutil create -volname "Claude Monitor" -srcfolder dist/stage -format UDRW "$RW" >/dev/null &&
         hdiutil attach "$RW" -nobrowse -mountpoint "$MNT" >/dev/null &&
         xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$MNT" &&
         hdiutil detach "$MNT" >/dev/null &&
         hdiutil convert "$RW" -ov -format UDZO -o dist/ClaudeMonitor.dmg >/dev/null; }; then
    echo "  · volume icon skipped"
    rm -f dist/stage/.VolumeIcon.icns
    hdiutil create -volname "Claude Monitor" -srcfolder dist/stage \
      -ov -format UDZO dist/ClaudeMonitor.dmg >/dev/null
  fi
  rm -rf dist/stage
  echo "▸ DMG: dist/ClaudeMonitor.dmg"
fi
