#!/bin/bash
# Double-click to install Spark
set -e
cd "$(dirname "$0")"
DEST="$HOME/Applications/Spark.app"
OLD="$HOME/Applications/Launcher.app"
BUNDLE_ID=com.johnzhang.launcher
for path in "$DEST" "$OLD"; do
  if [[ -L "$path" || ( -e "$path" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$path/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ) ]]; then
    echo "Unrelated application at $path. Stopping."
    exit 1
  fi
done
mkdir -p "$HOME/Applications"
WORK=$(mktemp -d "$HOME/Applications/.spark-build.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Spark.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
echo "Compiling..."
touch "$WORK/started"
swiftc -O -whole-module-optimization Launcher.swift Sessions/*.swift -o "$APP/Contents/MacOS/Spark"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Spark</string>
<key>CFBundleIdentifier</key><string>com.johnzhang.launcher</string>
<key>CFBundleDisplayName</key><string>Spark</string>
<key>CFBundleName</key><string>Spark</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSAppleEventsUsageDescription</key><string>Spark reads Chrome tabs and window info.</string>
</dict></plist>
PLIST

# App icon: build .icns from icon.png if present
if [ -f icon.png ]; then
  ICON_TMP="$WORK"
  ICONSET="$ICON_TMP/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz icon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) icon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  ICON="$APP/Contents/Resources/AppIcon.icns"
  if ! iconutil -c icns "$ICONSET" -o "$ICON"; then
    echo "Packing PNGs directly because iconutil could not encode the icon set."
    swift -module-cache-path "$ICON_TMP/cache" scripts/PackIcon.swift "$ICONSET" "$ICON"
  fi
fi

# Preserve the installed app's signing team when upgrading.
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"
team() { codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
for path in "$DEST" "$OLD"; do
  [[ -d "$path" ]] || continue
  previous=$(team "$path")
  if [[ -n "$previous" && "$previous" != "not set" && "$previous" != "$(team "$APP")" ]]; then
    echo "Original signing team unavailable. Keeping $path."
    exit 1
  fi
done

# Don't let a slow automatic build overwrite a newer edit.
if [[ "${LAUNCHER_AUTO_UPDATE:-}" == 1 && Launcher.swift -nt "$WORK/started" ]]; then
  echo "Source changed during build. Skipping the outdated version."
  exit 0
fi
swift scripts/StopSpark.swift "$BUNDLE_ID" "$DEST" "$OLD"

# Keep previous bundles recoverable until the new app opens.
BACKUP=$(mktemp -d "$HOME/Applications/.spark-previous.XXXXXXXX")
for path in "$DEST" "$OLD"; do
  [[ -d "$path" ]] || continue
  mv "$path" "$BACKUP/"
done
if ! mv "$APP" "$DEST" || ! open "$DEST"; then
  if [[ -d "$DEST" ]]; then mv "$DEST" "$WORK/failed.app"; fi
  for path in "$BACKUP"/*.app; do
    [[ -d "$path" ]] && mv "$path" "$HOME/Applications/"
  done
  if [[ -d "$DEST" ]]; then open "$DEST"; elif [[ -d "$OLD" ]]; then open "$OLD"; fi
  exit 1
fi
osascript - "$OLD" "$DEST" <<'APPLESCRIPT' || echo "Check Login Items in System Settings."
on run argv
  set oldPath to item 1 of argv
  set newPath to item 2 of argv
  tell application "System Events"
    delete (every login item whose path is oldPath)
    if not (exists (first login item whose path is newPath)) then
      make login item at end with properties {path:newPath, hidden:true}
    end if
  end tell
end run
APPLESCRIPT
rm -rf "$BACKUP"
echo "Spark installed and opened."
