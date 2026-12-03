#!/usr/bin/env bash
# The Sparkle EdDSA (Ed25519) signing key for Oh My TweetDeck updates.
#
# The private key (base64 32-byte seed) lives only in the login keychain, as a generic password:
#   service dev.unohee.OhMyTweetDeck.sparkle-ed25519, account release.
# It is created by /usr/bin/security, so `security` can read it back without a GUI prompt, which
# keeps release signing working from a headless session. It is never written to a file or a log.
# Its public half is SUPublicEDKey in Resources/Info.plist; every shipped app trusts only that key,
# so the private key must never be regenerated (that would orphan installed copies).
#
# Usage:
#   scripts/sparkle-key.sh ensure        create the key if the keychain has none; never replaces one
#   scripts/sparkle-key.sh public        print the base64 public key derived from the keychain key
#   scripts/sparkle-key.sh sign <file>   print the base64 EdDSA signature (sparkle:edSignature)
#   scripts/sparkle-key.sh private       print the private key, e.g. to back it up somewhere safe
set -euo pipefail

SERVICE="dev.unohee.OhMyTweetDeck.sparkle-ed25519"
ACCOUNT="release"
HERE="$(cd "$(dirname "$0")" && pwd)"

have_key() { security find-generic-password -s "$SERVICE" -a "$ACCOUNT" >/dev/null 2>&1; }
seed() { security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w; }

case "${1:-}" in
  ensure)
    if have_key; then
      echo "sparkle-key: keychain key exists; reusing it" >&2
    else
      # 32 random bytes are a valid Ed25519 seed. The value goes to `security -i` on stdin, so
      # it never appears in a process argument list.
      new="$(head -c 32 /dev/urandom | base64)"
      printf 'add-generic-password -s %s -a %s -l "Oh My TweetDeck Sparkle EdDSA key" -w %s\n' \
        "$SERVICE" "$ACCOUNT" "$new" | security -i >/dev/null
      unset new
      have_key || { echo "sparkle-key: could not store the key in the keychain" >&2; exit 1; }
      echo "sparkle-key: created a new key in the login keychain" >&2
    fi
    "$0" public
    ;;
  public)
    seed | swift "$HERE/ed25519.swift" public
    ;;
  sign)
    [ $# -eq 2 ] || { echo "usage: $0 sign <file>" >&2; exit 2; }
    seed | swift "$HERE/ed25519.swift" sign "$2"
    ;;
  private)
    seed
    ;;
  *)
    echo "usage: $0 ensure | public | sign <file> | private" >&2
    exit 2
    ;;
esac
