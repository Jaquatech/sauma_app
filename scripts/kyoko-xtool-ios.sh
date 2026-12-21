#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

WORKDIR="$HOME/projects/antigravity_iphone"
IOS_DIR="$WORKDIR/ios"

if ! xcrun -sdk iphoneos -show-sdk-path >/dev/null 2>&1; then
  echo "ERROR: iPhoneOS SDK not found on kyoko."
  echo "Install Xcode.app from the Mac App Store (or developer.apple.com), launch it once, then run:"
  echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  echo "  xtool setup"
  exit 1
fi

cd "$IOS_DIR"
echo "Using iOS SDK: $(xcrun -sdk iphoneos -show-sdk-path)"
echo "Running xtool dev (builds, signs, and deploys to connected iPhone)..."
xtool dev
