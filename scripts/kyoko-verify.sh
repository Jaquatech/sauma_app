#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

WORKDIR="$HOME/projects/antigravity_iphone"
IOS_DIR="$WORKDIR/ios"
mkdir -p "$IOS_DIR"

echo "--- Extracting ios.tar.gz ---"
rm -rf "$IOS_DIR/Sources" "$IOS_DIR/Tests" "$IOS_DIR/Package.swift" "$IOS_DIR/xtool.yml" "$IOS_DIR/Info.plist"
tar -xzf "$WORKDIR/ios.tar.gz" -C "$IOS_DIR"

echo "--- Checking toolchain ---"
swift --version
xtool --version

cd "$IOS_DIR"

echo "--- Building default xtool-compatible Swift package ---"
swift build

echo "--- Running AntigravityCoreSelfTest (unit + live reverse-tunneled bridge test) ---"
if [ -f "$WORKDIR/test.env" ]; then
  set -a
  source "$WORKDIR/test.env"
  set +a
fi
ANTIGRAVITY_MAC_RUNNER=1 swift run AntigravityCoreSelfTest

echo "--- Building macOS desktop preview executable ---"
ANTIGRAVITY_MAC_RUNNER=1 swift build -c release --product AntigravityDesktopPreview

BIN_PATH="$(ANTIGRAVITY_MAC_RUNNER=1 swift build -c release --product AntigravityDesktopPreview --show-bin-path)/AntigravityDesktopPreview"
APP_BUNDLE="$WORKDIR/AntigravityMobile.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/AntigravityMobile"
chmod +x "$APP_BUNDLE/Contents/MacOS/AntigravityMobile"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>AntigravityMobile</string>
    <key>CFBundleIdentifier</key>
    <string>com.antigravity.mobile.preview</string>
    <key>CFBundleName</key>
    <string>AntigravityMobile</string>
    <key>CFBundleDisplayName</key>
    <string>Antigravity</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "--- Ad-hoc codesigning AntigravityMobile.app ---"
xattr -cr "$APP_BUNDLE"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "--- Removing temporary test.env ---"
rm -f "$WORKDIR/test.env"

echo "--- SUCCESS ---"
ls -la "$APP_BUNDLE"
