#!/usr/bin/env bash
# Writes a one-item Sparkle appcast for a release zip, signed with the keychain EdDSA key
# (scripts/sparkle-key.sh). The enclosure points at the GitHub Release asset for <version>.
#
# Usage: scripts/appcast.sh <zip> <version> <build> <out.xml>
#   version = CFBundleShortVersionString, build = CFBundleVersion (what Sparkle compares)
# Env:   OMT_RELEASE_REPO        owner/name (default: unohee/oh-my-tweetdeck)
#        OMT_APPCAST_URL_PREFIX  enclosure URL prefix, for local tests (default: the release's
#                                download URL); the enclosure is <prefix>/<zip file name>
set -euo pipefail

[ $# -eq 4 ] || { echo "usage: $0 <zip> <version> <build> <out.xml>" >&2; exit 2; }
ZIP="$1" VERSION="$2" BUILD="$3" OUT="$4"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="${OMT_RELEASE_REPO:-unohee/oh-my-tweetdeck}"
PREFIX="${OMT_APPCAST_URL_PREFIX:-https://github.com/$REPO/releases/download/v$VERSION}"

test -s "$ZIP" || { echo "appcast: no zip at $ZIP" >&2; exit 1; }
NAME="$(basename "$ZIP")"
LENGTH="$(stat -f%z "$ZIP")"
SIG="$("$HERE/sparkle-key.sh" sign "$ZIP")"
[ -n "$SIG" ] || { echo "appcast: signing failed" >&2; exit 1; }
DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Oh My TweetDeck</title>
    <link>https://github.com/$REPO</link>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/$REPO/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="$PREFIX/$NAME" length="$LENGTH" type="application/octet-stream" sparkle:edSignature="$SIG"/>
    </item>
  </channel>
</rss>
XML
echo "appcast: wrote $OUT for $NAME ($VERSION build $BUILD)" >&2
