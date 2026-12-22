#!/bin/bash
# Sinh assets/AppIcon.icns và assets/AppIcon-1024.png từ scripts/make-icon.swift
set -e
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SET="$TMP/AppIcon.iconset"
swift scripts/make-icon.swift "$SET"
mkdir -p assets
iconutil -c icns "$SET" -o assets/AppIcon.icns
cp "$SET/icon_512x512@2x.png" assets/AppIcon-1024.png
# Giữ lại PNG từng cỡ để soi bằng mắt nếu cần
if [ -n "${ICON_PNG_DIR:-}" ]; then mkdir -p "$ICON_PNG_DIR" && cp "$SET/"*.png "$ICON_PNG_DIR/"; fi
echo "▸ assets/AppIcon.icns + assets/AppIcon-1024.png"
