#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

PROJ="$HOME/projects/sauma_app"
mkdir -p "$PROJ"
cd "$PROJ"
rm -rf ios server package.json sidecar scripts assets
tar -xzf "$PROJ/src.tar.gz" -C "$PROJ"

echo "--- Node bridge test on macOS ---"
npm test

echo "--- Generate QR PNG for Apple CIDetector verification ---"
rm -f "$PROJ/--" "$PROJ/test-qr.bmp"
QR_PAYLOAD="sauma://pair?v=1&host=100.88.1.2&port=8787&code=K7M9P2X4&fp=deadbeef01234567&name=KYOKO"
QR_PNG="$PROJ/test-qr.png"
QR_OUT="$QR_PNG" QR_TEXT="$QR_PAYLOAD" node -e "import fs from 'node:fs'; import { renderQrPng } from './server/src/qr.mjs'; fs.writeFileSync(process.env.QR_OUT, renderQrPng(process.env.QR_TEXT, 8, 4));"

echo "--- Default xtool SwiftPM build (single library product) ---"
cd "$PROJ/ios"
swift build

echo "--- SaumaCoreSelfTest with Apple CIDetector QR decode ---"
SAUMA_MAC_RUNNER=1 swift build --product SaumaCoreSelfTest
SAUMA_MAC_RUNNER=1 SAUMA_TEST_QR_BMP="$QR_PNG" SAUMA_TEST_QR_PAYLOAD="$QR_PAYLOAD" swift run --skip-build SaumaCoreSelfTest

echo "--- Package & ad-hoc codesign Sauma.app ---"
SAUMA_MAC_RUNNER=1 swift build --product SaumaDesktopPreview
BIN_DIR="$(SAUMA_MAC_RUNNER=1 swift build --product SaumaDesktopPreview --show-bin-path)"
APP_BUNDLE="$PROJ/Sauma.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/SaumaDesktopPreview" "$APP_BUNDLE/Contents/MacOS/Sauma"
chmod +x "$APP_BUNDLE/Contents/MacOS/Sauma"
cp "$PROJ/ios/Resources/AppIcon.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"
cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key><string>Sauma</string>
  <key>CFBundleName</key><string>Sauma</string>
  <key>CFBundleIdentifier</key><string>si.sauma.app</string>
  <key>CFBundleExecutable</key><string>Sauma</string>
  <key>CFBundleShortVersionString</key><string>1.2.0</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST
xattr -cr "$APP_BUNDLE"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
echo "KYOKO_SAUMA_ALL_OK"
