#!/bin/zsh
# Builds, signs, notarizes and publishes a Kayvni release on GitHub Releases. Installed copies
# read the Sparkle feed (releases/latest/download/appcast.xml) once a day and update themselves.
#   tools/release.sh <version> [notes.txt]
#   DRY_RUN=1 tools/release.sh <version>   builds, signs and packages; no notarization, no release
# Needs, once per Mac:
#   - the Developer ID Application certificate of no big deals s.r.o. in the login keychain
#   - a notarytool profile: xcrun notarytool store-credentials kayvni --apple-id <Apple ID> --team-id 2SYWDE59TA
#   - the Sparkle signing key "kayvni" in the login keychain (Sparkle's generate_keys --account kayvni);
#     its public half is SUPublicEDKey in App/project.yml. Lose it and installed copies can no longer update.
#   - gh signed in with push access to nobig-deals/kayvni
set -euo pipefail
VERSION=${1:?Usage: tools/release.sh <version> [notes.txt]}
NOTES=${2:-}
DRY=${DRY_RUN:-}
REPO=nobig-deals/kayvni
PROFILE=${NOTARY_PROFILE:-kayvni}
IDENTITY="Developer ID Application: no big deals s.r.o. (2SYWDE59TA)"
FEED="https://github.com/$REPO/releases/latest/download/appcast.xml"
cd "$(dirname "$0")/.."
ROOT=$PWD
DERIVED=$ROOT/.build/xcode-release
DIST=$ROOT/.build/dist

[[ $VERSION =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "The version must look like 1.2.3." >&2; exit 1; }
[[ -z $NOTES || -f $NOTES ]] || { echo "No notes file at $NOTES." >&2; exit 1; }
if [[ -z $DRY ]]; then
  [[ -z $(git status --porcelain) ]] || { echo "Commit or stash the changes first." >&2; exit 1; }
  git fetch -q origin main
  [[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || { echo "Check out and push main first: a release is built from origin/main." >&2; exit 1; }
  if gh release view "v$VERSION" -R $REPO >/dev/null 2>&1; then echo "v$VERSION is already released." >&2; exit 1; fi
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null || { echo "No working notarytool profile \"$PROFILE\" (see the top of this script)." >&2; exit 1; }
fi
# Sparkle compares build numbers, and the commit count on main only grows.
BUILD=$(git rev-list --count HEAD)

echo "Building Kayvni $VERSION ($BUILD)…"
mkdir -p .build
(cd App && xcodegen generate >/dev/null)
xcodebuild -project App/Kayvni.xcodeproj -scheme Kayvni -configuration Release -derivedDataPath "$DERIVED" \
  MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD KAYVNI_FEED_URL=$FEED build > "$DERIVED.log" 2>&1 \
  || { grep -E "error:" "$DERIVED.log" >&2; echo "The build failed; the log is in $DERIVED.log." >&2; exit 1; }
# Xcode writes the app's Sparkle pin into the package's Package.resolved; the package doesn't use Sparkle, so restore it.
git checkout -q -- Package.resolved

rm -rf "$DIST" && mkdir -p "$DIST"
APP=$DIST/Kayvni.app
ditto "$DERIVED/Build/Products/Release/Kayvni.app" "$APP"

# Sparkle ships its helpers signed ad hoc, and notarization needs every executable signed with the
# Developer ID. Kayvni isn't sandboxed, so Sparkle installs through Autoupdate and Updater.app and
# its XPC services can go.
SPARKLE=$APP/Contents/Frameworks/Sparkle.framework
rm -rf "$SPARKLE/Versions/B/XPCServices" "$SPARKLE/XPCServices"
sign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@"; }
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
sign --preserve-metadata=entitlements "$APP"
codesign --verify --deep --strict "$APP"

notarize() {
  echo "Notarizing $(basename "$1")…"
  local result id notary_status
  result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --timeout 30m --output-format json)
  id=$(print -r -- "$result" | python3 -c 'import json, sys; print(json.load(sys.stdin)["id"])')
  notary_status=$(print -r -- "$result" | python3 -c 'import json, sys; print(json.load(sys.stdin)["status"])')
  if [[ $notary_status != Accepted ]]; then
    xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
    echo "Apple did not accept $(basename "$1"): $notary_status." >&2
    exit 1
  fi
}

if [[ -z $DRY ]]; then
  ditto -c -k --keepParent "$APP" "$DIST/notarize.zip"
  notarize "$DIST/notarize.zip"
  rm "$DIST/notarize.zip"
  xcrun stapler staple -q "$APP"
fi

# The zip is what installed copies update from; the DMG is the download for people.
ditto -c -k --keepParent "$APP" "$DIST/Kayvni.zip"
STAGE=$DIST/dmg
mkdir "$STAGE"
ditto "$APP" "$STAGE/Kayvni.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Kayvni -srcfolder "$STAGE" -format UDZO -ov "$DIST/Kayvni.dmg"
rm -rf "$STAGE"
codesign --force --sign "$IDENTITY" --timestamp "$DIST/Kayvni.dmg"

if [[ -z $DRY ]]; then
  notarize "$DIST/Kayvni.dmg"
  xcrun stapler staple -q "$DIST/Kayvni.dmg"
  spctl --assess --type execute "$APP"
  echo "Gatekeeper accepts the app."
fi

# The appcast lists only this release; the feed URL always points at the latest one.
ENCLOSURE=$("$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update" --account kayvni "$DIST/Kayvni.zip")
MIN_OS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$APP/Contents/Info.plist")
DESCRIPTION=""
if [[ -n $NOTES ]]; then
  DESCRIPTION="
      <description sparkle:descriptionFormat=\"plain-text\"><![CDATA[$(cat "$NOTES")]]></description>"
fi
cat > "$DIST/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Kayvni</title>
    <link>https://github.com/$REPO/releases</link>
    <item>
      <title>Kayvni $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/v$VERSION</sparkle:fullReleaseNotesLink>$DESCRIPTION
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/Kayvni.zip" type="application/octet-stream" $ENCLOSURE/>
    </item>
  </channel>
</rss>
XML
(cd "$DIST" && shasum -a 256 Kayvni.dmg Kayvni.zip > SHA256SUMS.txt)
rm -rf "$APP"

if [[ -n $DRY ]]; then
  echo "Dry run: not notarized and not released. Files in $DIST:"
  ls -l "$DIST"
  exit 0
fi

# Asset names carry no version, so releases/latest/download/Kayvni.dmg always gets the newest.
NOTE_ARGS=(--generate-notes)
[[ -n $NOTES ]] && NOTE_ARGS=(--notes-file "$NOTES")
gh release create "v$VERSION" -R $REPO --target "$(git rev-parse HEAD)" --title "Kayvni $VERSION" "${NOTE_ARGS[@]}" \
  "$DIST/Kayvni.dmg" "$DIST/Kayvni.zip" "$DIST/appcast.xml" "$DIST/SHA256SUMS.txt"
echo "Released: https://github.com/$REPO/releases/tag/v$VERSION"
