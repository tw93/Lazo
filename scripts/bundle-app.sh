#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${1:-$ROOT/dist/Lazo.app}"
CONFIG="${2:-release}"
VERSION="${LAZO_VERSION:-0.1.0}"
BUILD_NUM="${LAZO_BUILD:-1}"

cd "$ROOT"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp -f "$BIN_DIR/LazoApp" "$MACOS_DIR/Lazo"
chmod +x "$MACOS_DIR/Lazo"

if command -v rsvg-convert >/dev/null 2>&1 && [ -f "$ROOT/assets/AppIcon.svg" ]; then
  ICONSET="$(mktemp -d)/LazoIcon.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    rsvg-convert -w "$sz" -h "$sz" "$ROOT/assets/AppIcon.svg" -o "$ICONSET/icon_${sz}x${sz}.png"
    dbl=$((sz * 2))
    rsvg-convert -w "$dbl" -h "$dbl" "$ROOT/assets/AppIcon.svg" -o "$ICONSET/icon_${sz}x${sz}@2x.png"
  done
  iconutil -c icns "$ICONSET" -o "$RES_DIR/LazoIcon.icns"
  rm -rf "$(dirname "$ICONSET")"
fi

if command -v rsvg-convert >/dev/null 2>&1 && [ -f "$ROOT/assets/MenuBarIcon.svg" ]; then
  rsvg-convert -w 18 -h 16 "$ROOT/assets/MenuBarIcon.svg" -o "$RES_DIR/MenuBarIcon.png"
  rsvg-convert -w 36 -h 33 "$ROOT/assets/MenuBarIcon.svg" -o "$RES_DIR/MenuBarIcon@2x.png"
fi

if [ -d "$ROOT/assets/l10n" ]; then
  for lproj in "$ROOT/assets/l10n/"*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$RES_DIR/"
  done
fi

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>zh-Hans</string>
  </array>
  <key>CFBundleExecutable</key>
  <string>Lazo</string>
  <key>CFBundleIconFile</key>
  <string>LazoIcon</string>
  <key>CFBundleIdentifier</key>
  <string>fun.tw93.lazo</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Lazo</string>
  <key>CFBundleDisplayName</key>
  <string>Lazo</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUM}</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>Lazo URL Handler</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>lazo</string>
      </array>
    </dict>
  </array>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Lazo probes local network devices to show online status and open direct Screen Sharing, RDP, or SSH sessions.</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
touch "$APP_DIR"
echo "Built and signed: $APP_DIR"
