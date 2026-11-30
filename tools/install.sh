#!/bin/zsh
# Builds the signed Release app and installs it to /Applications.
# Usage: tools/install.sh
set -euo pipefail
cd "$(dirname "$0")/../App"
xcodegen generate >/dev/null
# A failed build must not install the previous one.
xcodebuild -project Kayvni.xcodeproj -scheme Kayvni -configuration Release -derivedDataPath ../.build/xcode build > ../.build/xcode.log 2>&1 \
  || { git -C .. checkout -q -- Package.resolved; grep -E "error:" ../.build/xcode.log >&2; echo "The build failed; the log is in .build/xcode.log." >&2; exit 1; }
APP=../.build/xcode/Build/Products/Release/Kayvni.app
# Xcode writes the app's Sparkle pin into the package's Package.resolved; the package doesn't use Sparkle, so restore it.
git -C .. checkout -q -- Package.resolved
codesign --verify --deep --strict "$APP"
pkill -x Kayvni || true
sleep 1
rm -rf /Applications/Kayvni.app
ditto "$APP" /Applications/Kayvni.app
open /Applications/Kayvni.app
echo "Nainstalováno do /Applications/Kayvni.app"
