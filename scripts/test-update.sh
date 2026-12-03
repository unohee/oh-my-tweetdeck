#!/usr/bin/env bash
# End-to-end test of the real auto-update path, with Sparkle's own code and no GUI:
#   1. build the Developer ID signed app (scripts/build-app.sh with OMT_SIGN_ID=auto, default)
#   2. make two copies with the test bundle id dev.unohee.OhMyTweetDeck.updatetest:
#      old = 0.0.1 (build 1), new = 0.0.2 (build 2); both re-signed with the same identity
#   3. zip the new copy and publish it with scripts/appcast.sh (keychain EdDSA key), served on
#      127.0.0.1 (an IP literal, so App Transport Security does not apply)
#   4. UpdateProbe (Sources/UpdateProbe) runs Sparkle's SPUUpdater against the old copy:
#      Sparkle downloads, checks the EdDSA signature and code-signing continuity, and installs
#   5. assert the old copy's path now holds build 2 and still verifies
# The person's real app (dev.unohee.OhMyTweetDeck), its defaults and web data are never touched,
# and the updated app is never launched. Prints "update ok" last on success.
#
# Usage: scripts/test-update.sh
# Env:   OMT_SIGN_ID  identity for build-app.sh (default: auto). Must be a Developer ID identity:
#                     Sparkle compares the update's signature with the installed copy's.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TEST_ID="dev.unohee.OhMyTweetDeck.updatetest"
PY="${OMT_PYTHON:-$HOME/dev/mlx_env/bin/python}"
fail() { echo "test-update: $*" >&2; exit 1; }

command -v "$PY" >/dev/null || PY="$(command -v python3)"

work="$(mktemp -d)"
server=""
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  mkdir -p "$ROOT/trash"
  mv "$work" "$ROOT/trash/test-update-$(date +%Y%m%d%H%M%S)-$$" 2>/dev/null || true
  defaults delete "$TEST_ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# 1. Signed build and the identity that signed it (by SHA-1, since two certificates share a name).
OMT_SIGN_ID="${OMT_SIGN_ID:-auto}" scripts/build-app.sh release >/dev/null
APP="$ROOT/build/OhMyTweetDeck.app"
(cd "$work" && codesign -d --extract-certificates="$work/cert" "$APP" 2>/dev/null)
HASH="$(openssl x509 -inform DER -in "$work/cert0" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
[ -n "$HASH" ] || fail "cannot read the signing identity of $APP"
codesign -dvv "$APP" > "$work/sig.txt" 2>&1
grep -q 'Authority=Developer ID Application' "$work/sig.txt" || fail "$APP is not Developer ID signed"

# A free port on 127.0.0.1.
PORT="$("$PY" -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
FEED="http://127.0.0.1:$PORT/appcast.xml"

# 2. Old and new test copies.
make_copy() {  # $1 = dir, $2 = short version, $3 = build
  mkdir -p "$1"
  ditto "$APP" "$1/OhMyTweetDeck.app"
  local plist="$1/OhMyTweetDeck.app/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "$TEST_ID" "$plist"
  plutil -replace CFBundleShortVersionString -string "$2" "$plist"
  plutil -replace CFBundleVersion -string "$3" "$plist"
  plutil -replace SUFeedURL -string "$FEED" "$plist"
  plutil -replace SUEnableAutomaticChecks -bool NO "$plist"
  codesign --force --sign "$HASH" --options runtime --timestamp=none \
    --entitlements "$ROOT/Resources/OhMyTweetDeck.entitlements" "$1/OhMyTweetDeck.app" 2>/dev/null
  codesign --verify --strict --deep "$1/OhMyTweetDeck.app"
}
make_copy "$work/old" 0.0.1 1
make_copy "$work/new" 0.0.2 2

# 3. Publish the new copy locally, through the same appcast script the release uses.
mkdir -p "$work/srv"
ZIP="$work/srv/OhMyTweetDeck-0.0.2-macos.zip"
(cd "$work/new" && ditto -c -k --keepParent OhMyTweetDeck.app "$ZIP")
OMT_APPCAST_URL_PREFIX="http://127.0.0.1:$PORT" scripts/appcast.sh "$ZIP" 0.0.2 2 "$work/srv/appcast.xml"
scripts/verify-appcast.sh "$ZIP" "$work/srv/appcast.xml" \
  "$(plutil -extract SUPublicEDKey raw "$work/old/OhMyTweetDeck.app/Contents/Info.plist")" >/dev/null

"$PY" -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$work/srv" >"$work/server.log" 2>&1 &
server=$!
for _ in $(seq 1 50); do curl -fsS -o /dev/null "$FEED" 2>/dev/null && break; sleep 0.2; done
curl -fsS -o /dev/null "$FEED" || fail "local appcast server did not start"

# 4. Sparkle's own update path.
swift build -c release --product UpdateProbe >/dev/null
PROBE="$(swift build -c release --show-bin-path)/UpdateProbe"
rc=0
"$PROBE" "$work/old/OhMyTweetDeck.app" "$FEED" || rc=$?
[ "$rc" = 0 ] || fail "UpdateProbe exited $rc"

# 5. The old copy's path now holds the new build, still correctly signed.
OLD="$work/old/OhMyTweetDeck.app"
[ "$(plutil -extract CFBundleVersion raw "$OLD/Contents/Info.plist")" = 2 ] || fail "installed build is not 2"
[ "$(plutil -extract CFBundleShortVersionString raw "$OLD/Contents/Info.plist")" = 0.0.2 ] || fail "installed version is not 0.0.2"
codesign --verify --strict --deep "$OLD" || fail "installed copy does not verify"
grep -q 'GET /OhMyTweetDeck-0.0.2-macos.zip' "$work/server.log" || fail "the update zip was never downloaded"
echo "update ok"
