#!/bin/bash
# Double-click to install Launcher
set -e
cd "$(dirname "$0")"
pkill Launcher 2>/dev/null || true
sleep 0.5
APP="$HOME/Applications/Launcher.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
echo "Compiling..."
swiftc -O -whole-module-optimization Launcher.swift Sessions/*.swift -o "$APP/Contents/MacOS/Launcher"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Launcher</string>
<key>CFBundleIdentifier</key><string>com.johnzhang.launcher</string>
<key>CFBundleName</key><string>Launcher</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSAppleEventsUsageDescription</key><string>Launcher reads Chrome tabs and window info.</string>
</dict></plist>
PLIST

# App icon: build .icns from icon.png if present
if [ -f icon.png ]; then
  ICONSET=$(mktemp -d)/AppIcon.iconset
  mkdir -p "$ICONSET"
  for sz in 16 32 64 128 256 512; do
    sips -z $sz $sz icon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) icon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Sign with Apple Development identity if available (keeps Accessibility
# permission across rebuilds), otherwise ad-hoc.
IDENTITY=$(security find-identity -v -p codesigning | grep "Apple Development" | head -1 | sed -E 's/.*"(.*)"/\1/')
if [ -n "$IDENTITY" ]; then
  echo "Signing with: $IDENTITY"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "No Apple Development identity found, ad-hoc signing."
  echo "Note: Accessibility permission will reset on every rebuild."
  codesign --force --sign - "$APP"
fi
# Login item (start at login), ignore duplicates
osascript -e 'tell application "System Events" to make login item at end with properties {path:"'"$APP"'", hidden:true}' >/dev/null 2>&1 || true
pkill Launcher 2>/dev/null || true
sleep 1
open "$APP" || { sleep 2; open "$APP"; }
echo "Launcher installed and opened."

