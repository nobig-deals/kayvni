#!/bin/zsh
# Builds the signed Release app and installs it to /Applications.
# Usage: tools/install.sh
set -euo pipefail
cd "$(dirname "$0")/../App"
xcodegen generate >/dev/null
xcodebuild -project Kayvni.xcodeproj -scheme Kayvni -configuration Release -derivedDataPath ../.build/xcode build | grep -E "error|BUILD" || true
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
