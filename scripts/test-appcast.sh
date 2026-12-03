#!/usr/bin/env bash
# Offline test of the appcast path with the real keychain key: builds a dummy zip, writes its
# appcast with scripts/appcast.sh, and checks scripts/verify-appcast.sh accepts it and rejects a
# same-length tampered copy and a wrong key. Leaves the good zip and appcast.xml in <outdir>.
# Prints "appcast ok" last on success.
#
# Usage: scripts/test-appcast.sh <outdir>
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <outdir>" >&2; exit 2; }
OUT="$1"; mkdir -p "$OUT"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY="$(plutil -extract SUPublicEDKey raw "$ROOT/Resources/Info.plist")"
[ "$("$ROOT/scripts/sparkle-key.sh" public)" = "$KEY" ] \
  || { echo "test-appcast: keychain key does not match SUPublicEDKey" >&2; exit 1; }

src="$(mktemp -d)"
trap 'mv "$src" "$ROOT/trash/test-appcast-$$" 2>/dev/null || true' EXIT
mkdir -p "$ROOT/trash" "$src/OhMyTweetDeck.app/Contents"
head -c 4096 /dev/urandom > "$src/OhMyTweetDeck.app/Contents/payload"
ZIP="$OUT/OhMyTweetDeck-0.0.0-test-macos.zip"
(cd "$src" && ditto -c -k --keepParent OhMyTweetDeck.app "$ZIP")

"$ROOT/scripts/appcast.sh" "$ZIP" 0.0.0-test 1 "$OUT/appcast.xml"
"$ROOT/scripts/verify-appcast.sh" "$ZIP" "$OUT/appcast.xml" "$KEY"

cp "$ZIP" "$src/tampered.zip"
printf 'Z' | dd of="$src/tampered.zip" bs=1 seek=64 conv=notrunc 2>/dev/null
cp "$OUT/appcast.xml" "$src/tampered.xml"
sed -i '' "s|$(basename "$ZIP")|tampered.zip|" "$src/tampered.xml"
if "$ROOT/scripts/verify-appcast.sh" "$src/tampered.zip" "$src/tampered.xml" "$KEY" 2>/dev/null; then
  echo "test-appcast: a tampered zip verified" >&2; exit 1
fi
other="$(head -c 32 /dev/urandom | base64 | swift "$ROOT/scripts/ed25519.swift" public)"
if "$ROOT/scripts/verify-appcast.sh" "$ZIP" "$OUT/appcast.xml" "$other" 2>/dev/null; then
  echo "test-appcast: a wrong key verified" >&2; exit 1
fi
echo "appcast ok"
