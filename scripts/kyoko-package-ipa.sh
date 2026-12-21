#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

WORKDIR="$HOME/projects/antigravity_iphone"
IOS_DIR="$WORKDIR/ios"
TAG="${1:-v1.1.0}"

if ! xcrun -sdk iphoneos -show-sdk-path >/dev/null 2>&1; then
  echo "ERROR: iPhoneOS SDK not found on kyoko."
  echo "Install Xcode.app from the Mac App Store, launch it once, then run:"
  echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  echo "  xtool setup"
  exit 1
fi

cd "$IOS_DIR"
echo "Building release iOS package with xtool..."
xtool dev build

echo "Once you have your unsigned/signed AntigravityMobile.ipa, publish to GitHub with:"
echo "  gh release create $TAG AntigravityMobile.ipa altstore-source.json --generate-notes"
