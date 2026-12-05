#!/bin/sh
# Builds the app and packages it as build/Cleem.app (local ad hoc signature).
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
APP="$ROOT/build/Cleem.app"
CONFIG=${CONFIG:-release}
# Bundle id: $BUNDLE_ID, else the one in Config/Signing.local.xcconfig if literal, else dev.cleem.app.
LOCAL_ID=$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER *= *//p' "$HERE/Config/Signing.local.xcconfig" 2>/dev/null | grep -v '\$' | tail -1 || true)
BUNDLE_ID=${BUNDLE_ID:-${LOCAL_ID:-dev.cleem.app}}

swift build --package-path "$HERE" -c "$CONFIG"
BIN=$(swift build --package-path "$HERE" -c "$CONFIG" --show-bin-path)/Cleem

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cleem"
# Icon: regenerate with `swift app/make-icon.swift app/Resources/AppIcon.icns`.
cp "$HERE/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Cleem</string>
  <key>CFBundleDisplayName</key><string>Cleem</string>
  <key>CFBundleExecutable</key><string>Cleem</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>Cleem connects over Bluetooth to the Airzone air conditioning controller.</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "$APP"
