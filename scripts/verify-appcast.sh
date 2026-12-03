#!/usr/bin/env bash
# The one appcast verifier, shared by release.sh (before upload), verify-release.sh (after
# publishing) and test-appcast.sh. Checks the single enclosure against <zip>:
#   - the enclosure URL ends with the zip's file name
#   - length equals the zip's size
#   - sparkle:edSignature is a valid Ed25519 signature of the zip for <SUPublicEDKey>
# Needs only scripts/ and the Xcode toolchain (CryptoKit): no .build, no Sparkle tools, no network.
#
# Usage: scripts/verify-appcast.sh <zip> <appcast.xml> <SUPublicEDKey>
# Prints "appcast verified <file name>" and exits 0, or names the failed check and exits 1.
set -euo pipefail

[ $# -eq 3 ] || { echo "usage: $0 <zip> <appcast.xml> <SUPublicEDKey>" >&2; exit 2; }
ZIP="$1" XML="$2" KEY="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
fail() { echo "verify-appcast: $*" >&2; exit 1; }

test -s "$ZIP" || fail "no zip at $ZIP"
test -s "$XML" || fail "no appcast at $XML"
[ "$(grep -c '<enclosure' "$XML")" = 1 ] || fail "expected exactly one enclosure"
enc="$(tr '\n' ' ' < "$XML" | grep -o '<enclosure[^>]*>')"
attr() { sed -n "s/.*[[:space:]]$1=\"\\([^\"]*\\)\".*/\\1/p" <<<"$enc"; }
url="$(attr url)"; len="$(attr length)"; sig="$(attr 'sparkle:edSignature')"
[ -n "$url" ] && [ -n "$len" ] && [ -n "$sig" ] || fail "enclosure lacks url, length or edSignature"

name="$(basename "$ZIP")"
[ "${url##*/}" = "$name" ] || fail "enclosure URL $url does not name $name"
[ "$len" = "$(stat -f%z "$ZIP")" ] || fail "length $len does not match the zip size $(stat -f%z "$ZIP")"
swift "$HERE/ed25519.swift" verify "$KEY" "$sig" "$ZIP" || fail "EdDSA signature does not verify for $name"
echo "appcast verified $name"
