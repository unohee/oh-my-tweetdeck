#!/usr/bin/env bash
# Downloads the pinned Sparkle release into Vendor/Sparkle (gitignored) and checks its SHA-256.
# Package.swift links Vendor/Sparkle/Sparkle.xcframework as a path-based binary target, and the
# release scripts use Vendor/Sparkle/bin/{sign_update,generate_keys}.
#
# Why not a remote SwiftPM binary target: on the dev Mac SwiftPM's own artifact downloader hung
# at "Downloading binary artifact" (2026-12-03, twice, 10+ minutes) while curl fetched the same
# zip in seconds. This script is the same artifact, the same checksum, without that downloader.
#
# Idempotent: exits at once when the pinned version is already unpacked.
# Usage: scripts/fetch-sparkle.sh
set -euo pipefail

VERSION="2.10.1"
SHA256="4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
URL="https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-for-Swift-Package-Manager.zip"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/Sparkle"
STAMP="$DEST/.version"

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$VERSION" ] && [ -d "$DEST/Sparkle.xcframework" ]; then
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 --max-time 300 -o "$tmp/sparkle.zip" "$URL"
actual="$(shasum -a 256 "$tmp/sparkle.zip" | cut -d' ' -f1)"
[ "$actual" = "$SHA256" ] || { echo "fetch-sparkle: checksum mismatch ($actual)" >&2; exit 1; }

mkdir -p "$tmp/x"
ditto -x -k "$tmp/sparkle.zip" "$tmp/x"
test -d "$tmp/x/Sparkle.xcframework" || { echo "fetch-sparkle: no Sparkle.xcframework in the zip" >&2; exit 1; }

# Replace a stale unpack by moving it aside (never rm a directory we did not just create).
if [ -e "$DEST" ]; then
  mkdir -p "$ROOT/trash"
  mv "$DEST" "$ROOT/trash/Sparkle-stale-$(date +%Y%m%d%H%M%S)"
fi
mkdir -p "$ROOT/Vendor"
mv "$tmp/x" "$DEST"
echo "$VERSION" > "$STAMP"
echo "Sparkle $VERSION unpacked in $DEST"
