#!/usr/bin/env bash
# Verifies a published release the way a user gets it: downloads the public zip and .sha256,
# checks the checksum, then the Developer ID signature, hardened runtime, stapled notarization
# ticket, Gatekeeper assessment and bundle version. From 0.2.0 on it also checks the release's own
# appcast.xml (pinned to v<version>, never "latest"): its versions match the bundle, and
# scripts/verify-appcast.sh accepts it for the zip with the bundle's SUPublicEDKey.
# Prints "release ok <version>" on success.
#
# Usage: scripts/verify-release.sh [version]   (default: CFBundleShortVersionString in Resources/Info.plist)
# Env:   OMT_RELEASE_REPO   owner/name on GitHub (default: unohee/oh-my-tweetdeck)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="${OMT_RELEASE_REPO:-unohee/oh-my-tweetdeck}"
VERSION="${1:-$(plutil -extract CFBundleShortVersionString raw "$ROOT/Resources/Info.plist")}"
ZIP_NAME="OhMyTweetDeck-$VERSION-macos.zip"
BASE="https://github.com/$REPO/releases/download/v$VERSION"

fail() { echo "verify-release: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 -o "$tmp/$ZIP_NAME" "$BASE/$ZIP_NAME" || fail "cannot download $BASE/$ZIP_NAME"
curl -fsSL --retry 3 -o "$tmp/$ZIP_NAME.sha256" "$BASE/$ZIP_NAME.sha256" || fail "cannot download $ZIP_NAME.sha256"
(cd "$tmp" && shasum -a 256 -c "$ZIP_NAME.sha256" >/dev/null) || fail "checksum mismatch"

ditto -x -k "$tmp/$ZIP_NAME" "$tmp/x"
APP="$tmp/x/OhMyTweetDeck.app"
test -d "$APP" || fail "zip does not contain OhMyTweetDeck.app"

codesign --verify --strict --deep "$APP" || fail "signature does not verify"
info="$(codesign -dvv "$APP" 2>&1)"
grep -q 'Authority=Developer ID Application' <<<"$info" || fail "not signed with a Developer ID Application identity"
grep -q 'flags=.*runtime' <<<"$info" || fail "hardened runtime is off"
xcrun stapler validate "$APP" >/dev/null || fail "no valid stapled notarization ticket"
spctl --assess --type execute "$APP" 2>/dev/null || fail "Gatekeeper rejects the app"

built="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
[ "$built" = "$VERSION" ] || fail "bundle reports $built, expected $VERSION"

if [ "$(printf '%s\n%s\n' 0.2.0 "$VERSION" | sort -V | head -1)" = 0.2.0 ]; then
  test -d "$APP/Contents/Frameworks/Sparkle.framework" || fail "Sparkle.framework missing from the bundle"
  key="$(plutil -extract SUPublicEDKey raw "$APP/Contents/Info.plist")" || fail "no SUPublicEDKey in the bundle"
  build="$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")"
  curl -fsSL --retry 3 -o "$tmp/appcast.xml" "$BASE/appcast.xml" || fail "cannot download $BASE/appcast.xml"
  grep -q "<sparkle:version>$build</sparkle:version>" "$tmp/appcast.xml" || fail "appcast sparkle:version is not $build"
  grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$tmp/appcast.xml" \
    || fail "appcast shortVersionString is not $VERSION"
  grep -q "url=\"$BASE/$ZIP_NAME\"" "$tmp/appcast.xml" || fail "appcast enclosure is not $BASE/$ZIP_NAME"
  "$ROOT/scripts/verify-appcast.sh" "$tmp/$ZIP_NAME" "$tmp/appcast.xml" "$key" >/dev/null \
    || fail "appcast does not verify for $ZIP_NAME"
fi

echo "release ok $VERSION"
