#!/bin/bash
# Builds Halo, gives it an icon, and installs it into Applications (so it shows up in Launchpad).
# Needs only the Command Line Tools: xcode-select --install
set -e
cd "$(dirname "$0")"
APP=Halo.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if ! swiftc -O -target "$(uname -m)-apple-macos13.0" -o "$APP/Contents/MacOS/Halo" main.swift 2> /tmp/halo_build.log; then
  echo ""
  echo "=== BUILD FAILED. Errors (warnings hidden): ==="
  grep -A6 "error:" /tmp/halo_build.log | head -60
  echo "=== Paste the block above to Claude ==="
  rm -rf "$APP"
  exit 1
fi

# icon.png (1024x1024) -> AppIcon.icns
if [ -f icon.png ]; then
  SET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) icon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Halo</string>
  <key>CFBundleDisplayName</key><string>Halo</string>
  <key>CFBundleIdentifier</key><string>com.local.halo</string>
  <key>CFBundleExecutable</key><string>Halo</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSUIElement</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Halo listens to system audio to pulse with your music. It never records your screen.</string>
  <key>NSAppleEventsUsageDescription</key><string>Halo asks Music and Spotify for the current track, playback position and album art, for lyrics and matching colors.</string>
</dict></plist>
PLIST

xattr -cr "$APP"
codesign --force --deep --sign - "$APP"

# install (Launchpad reads /Applications)
pkill -x Halo 2>/dev/null || true
DEST=/Applications
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
rm -rf "$DEST/$APP"
ditto "$APP" "$DEST/$APP"
touch "$DEST/$APP"

# every rebuild changes the ad-hoc signature, so stale permissions are cleared; macOS will ask again
tccutil reset ScreenCapture com.local.halo >/dev/null 2>&1 || true
tccutil reset AppleEvents com.local.halo >/dev/null 2>&1 || true

echo "Installed to $DEST/$APP"
open "$DEST/$APP" || { nohup "$DEST/$APP/Contents/MacOS/Halo" >/dev/null 2>&1 & disown; }
