<p align="center">
  <img src="omt-logo.svg" width="128" height="128" alt="Oh My TweetDeck logo">
</p>

# Oh My TweetDeck

A TweetDeck-style macOS app for the multi-network era: watch **X, Threads and Instagram**
feeds side by side in columns, and send **one message to all of them** from a single
compose panel.

Inspired by [OldTweetDeck](https://github.com/dimdenGD/OldTweetDeck) (MIT), which brings
the classic TweetDeck back for X. This app takes the idea — parallel columns plus a
compose panel — and applies it across services. It does not include OldTweetDeck code or
the original TweetDeck bundle.

## How it works

| | Columns (reading) | Posting |
|---|---|---|
| **X** | x.com in a WKWebView | Your logged-in x.com session: the app opens x.com's own intent composer prefilled with your text in a visible sheet and presses Post. No API key. |
| **Threads** | threads.com in a WKWebView | Official [Threads API](https://developers.facebook.com/docs/threads/posts) (`graph.threads.com/v1.0`): create container → wait for `FINISHED` → publish. |
| **Instagram** | instagram.com in a WKWebView | Official [Instagram API with Instagram Login](https://developers.facebook.com/docs/instagram-platform/content-publishing) (`graph.instagram.com`). Professional accounts only, and **every post needs an image** at a public https JPEG URL. |

- No service offers a home-feed API, so columns are the real websites. Every column shares
  one persistent web data store: log in once per service and all its columns stay logged in.
  The logins are also kept in the Keychain and survive a quit, a crash of the app or the Mac, and a crash of
  WebKit's network process; a log-out stays one. A crash within a fraction of a second of a log-in or log-out
  can undo it. If the Keychain refuses access, the app says nothing and only WebKit's own copy is left.
- Columns use a desktop Safari user agent, which gives all three sites a narrow responsive
  layout without "open the app" interstitials (checked 2026-11-24).
- API tokens live in the macOS Keychain, never in files. They are sent in the
  `Authorization` header, not the URL.
- One failing service never blocks the others; each target reports its own result, and the
  draft is kept until every target succeeds. Pressing Post again sends only to the services that
  did not get it, even after you edit the text. Click a delivered service to send it there again,
  or empty the draft to start a new post.
- The draft outlives the app. After a quit, a crash or an update the composer opens with the text, the
  picture and each service's result as they were; a crash costs about the last second of typing. A
  service that was being published to when the app went away is marked *may have been posted* and left
  out of the retry. The draft is one file beside the column layout, with a copy of its picture, and
  is deleted once it is sent everywhere or emptied.
- When a publish answer is lost, the app asks Threads or Instagram what became of the post. If
  that is unreadable too, it says the post *may* be out and leaves that service out of the retry.
- An AI rewrite (✦) is told to leave links, @mentions and #hashtags as they are. When it changed, lost or
  added one anyway, the composer names it; *Undo AI edit* brings your text back. An answer that the model
  did not finish is not used.

## Install

Download `OhMyTweetDeck-<version>-macos.zip` from the
[Releases page](https://github.com/unohee/oh-my-tweetdeck/releases/latest), unzip it, and
move `OhMyTweetDeck.app` to Applications. Release builds are signed with a Developer ID
certificate (hardened runtime) and notarized by Apple, so Gatekeeper opens them without a
warning. Each release also has a `.sha256` file for the zip:

```bash
shasum -a 256 -c OhMyTweetDeck-<version>-macos.zip.sha256
```

Requires macOS 14+ on Apple Silicon.

## Updates

From 0.2.0 on the app updates itself with [Sparkle](https://sparkle-project.org). It checks once
a day, and *Oh My TweetDeck → Check for Updates…* checks now. Sparkle's update window offers to
install future updates automatically. Every update is signed with the project's EdDSA key and
Sparkle refuses one whose signature or code signature does not match the installed app.

0.1.x has no updater: install 0.2.0 by hand once, and later versions arrive through the app.

## Requirements

- macOS 14+, Xcode 16+ (Swift 6 toolchain)
- Threads: a Meta app with `threads_basic` + `threads_content_publish`, your Threads user ID
  and an access token. Until the app has advanced access, it can post only for Threads testers
  added to the app, which includes yourself.
- Instagram: a professional (Business/Creator) account, an app with
  `instagram_business_basic` + `instagram_business_content_publish`, the account ID and a token.

## Build and run

```bash
scripts/fetch-sparkle.sh      # once: pinned Sparkle 2 into Vendor/ (checksum-verified)
swift test                    # core logic tests (no network)
scripts/build-app.sh          # → build/OhMyTweetDeck.app (ad-hoc signed)
open build/OhMyTweetDeck.app
```

The app links Sparkle (auto-update) from `Vendor/Sparkle`, which is gitignored.
`scripts/fetch-sparkle.sh` downloads the pinned release and checks its SHA-256;
`scripts/build-app.sh` runs it for you and copies `Sparkle.framework` into the bundle.

Always run from the `.app`: its fixed bundle id (`dev.unohee.OhMyTweetDeck`) scopes your web
logins and Keychain items. `swift run` works for quick UI checks but uses a different identity.

### Signing and releases

`scripts/build-app.sh` signs ad-hoc by default, which is enough for local development. Set
`OMT_SIGN_ID` to sign with a Developer ID identity instead, with the hardened runtime and a
secure timestamp. Use an identity name or SHA-1 hash, or `auto`. `auto` lists the keychain's
"Developer ID Application" identities by SHA-1 hash, probe-signs a throwaway file with each and
uses the first that works, so a duplicate-named certificate or a CI keychain that shadows the
key cannot break a release:

```bash
OMT_SIGN_ID=auto scripts/build-app.sh release   # Developer ID signed bundle
scripts/notarize.sh                             # notarize, staple, write build/*.zip + .sha256
scripts/release.sh                              # build, notarize and publish the GitHub Release
```

`scripts/notarize.sh` uses a `notarytool` keychain profile (`OMT_NOTARY_PROFILE`, default
`intrect`). `scripts/release.sh` reads the version from `Resources/Info.plist`. It publishes
`v<version>` with the zip and its checksum. If that release already has both files, it does
nothing, and it never replaces or deletes an existing release.

Updates are signed with an EdDSA (Ed25519) key. Its private half lives only in the login
keychain (service `dev.unohee.OhMyTweetDeck.sparkle-ed25519`, account `release`); its public
half is `SUPublicEDKey` in `Resources/Info.plist`. `scripts/sparkle-key.sh ensure` creates it
once and never replaces it, `public` prints the public key, and `private` prints the private
key so you can back it up (a password manager, not a file in the repo). If the key is lost,
installed copies can no longer verify updates and must be reinstalled by hand once.

`scripts/test-update.sh` checks the whole update path before a release. It builds two Developer
ID signed copies under a test bundle id (`dev.unohee.OhMyTweetDeck.updatetest`, builds 1 and 2),
serves a signed appcast on 127.0.0.1, and lets Sparkle's own updater (driven by the
`UpdateProbe` test target, no GUI) install build 2 over build 1. It prints `update ok`.

## Using it

- **Add column**: toolbar `+` → pick a preset, or "Custom path…" for any page on the service
  (a profile, list, or `/search?q=…&f=live`). A pasted page address works too.
- **Column menu (…)**: go home, move left/right, remove. A removed column closes its page; the
  others keep theirs, with the post you were reading at the top. The layout is saved to
  `~/Library/Application Support/dev.unohee.OhMyTweetDeck/columns.json`.
  A damaged file, or one from a newer version, loses only the entries that cannot be read, and
  before the next save the original is kept beside it as `columns.original-1.json` (`filters.json`
  likewise).
- **Auto-refresh**: toolbar clock menu → Off, or every 1/2/5/10/15 min (default 5). A column
  reloads only when it is idle: on its home page, near the top, nothing typed or focused, no
  dialog open and nothing playing with sound. A busy column is checked again 30 s later.
  For a quick test:
  `build/OhMyTweetDeck.app/Contents/MacOS/OhMyTweetDeck -autoRefreshSeconds 60`; decisions are
  logged under the `auto-refresh` category (`log stream --level debug --predicate 'category == "auto-refresh"'`).
- **Recovery**: a column whose web page crashed reloads the page it was showing, also with
  auto-refresh off; one that crashes again and again is tried less and less often, at most every 5 min.
  A page that has not answered for 2 min is replaced by a fresh copy, which loses what was typed
  into it. A load still unfinished after 2 min no longer holds up the auto-refresh.
- **Refresh now**: ⌘R or the toolbar ↻ button reloads every column, even one that is scrolled or
  playing. Only a column holding unsent text is left alone, even if you typed it while the
  refresh was under way, and its reload button turns orange. The
  button in a column header reloads that column without asking; it shows a spinner while loading,
  turns orange when a load failed, and its tooltip has the time of the last update.
- **Links**: links to other sites open in your default browser, including the ones the
  sites wrap in a redirect address of their own. Posts and profiles open in the column.
- **Compose** (⌘N toggles, ⌘↩ posts): pick targets; each shows its remaining length in that
  service's own counting. X is exact, the same number as X's own twitter-text 3.1.0 (CJK/emoji = 2,
  link = 23, "example.com" without https:// is a link too). Threads: emoji = UTF-8 bytes.
  Post also stays off for more than 30 hashtags or 20 @ tags on Instagram, more than 5 different
  links on Threads, and an image URL on a private network, because Meta refuses those.
- **Accounts…** (⌘,): Threads and Instagram credentials, image storage and the AI server. *Ready* means the app
  can send with what is typed there. Line breaks, quotes, a missing `https://` or a bucket that is also in the
  endpoint are understood; anything else that cannot work is named under the title, with its field.
- **Hide ads** (toolbar 🚫 button, on by default): removes feed posts labelled Ad / Promoted /
  Sponsored (or 광고 / 스폰서 and a few other languages) in X, Threads and Instagram columns, and
  the feed-ad slots of YouTube. It matches the label text, not class names, so it survives layout
  changes better, but a site that changes or hides its label defeats it. Video player ads are not
  touched. The switch is stored as `hideAds` in the app's preferences.
- **Feed filter** (Threads columns, Settings → Feed filter): collapses posts you don't want into
  a one-line stub (click to show, ⌥-click to hide that account). The header shows how many
  were hidden. Profiles and single posts are never filtered.

## Feed filter (Threads)

Threads has no home-feed API, so a content script in Threads columns reads each post
(handle, text, post id) and the app decides natively:

1. **Rules** (instant, on your Mac): always-show accounts, hidden accounts, handle patterns
   (default `.ai`), keywords and hook phrases, matched in any letter case. Saved in
   `filters.json` next to `columns.json`.
2. **Clef** (optional, off by default): posts with text that the rules let through are judged by a local
   [clef-flash](https://huggingface.co/mlx-community/clef-flash-4bit) SystemOne server, one post at
   a time, against your own "hide posts like…" description. Post text goes only to that server.

```bash
cd ~/dev/clef-flash && source .venv/bin/activate
SNAP=$(hf download mlx-community/clef-flash-4bit --quiet)
python "$SNAP/clef_mlx.py" serve --port 8765      # the app's default URL is http://127.0.0.1:8765
```

If the server is down or answers garbage (anything but a probability from 0 to 1 for each question
asked), posts are shown and the header turns orange; the rules keep working. If Threads changes its
markup so no post on the page, or no text in any of them, can be read, the header shows a warning.
A post whose link cannot be read is never hidden; where only the text is missing, the account rules
still work.

## Layout

```
Sources/OhMyTweetDeckCore/   UI-free logic, unit-tested
  Service.swift              services, origins, feed presets, limits
  Column.swift               column model + JSON store
  LinkPolicy.swift           column or browser: where a link opens
  ColumnRecovery.swift       when a crashed or stuck column is brought back
  TextMetrics.swift          per-service length counting
  XTextLength.swift          X's count, ported from twitter-text; TwitterTextTables.swift is
                             generated by testing/twitter_text_270101_v1.js
  UnicodeNormalization.swift NFC with its own tables, so a count does not depend on macOS
  DraftAssistant.swift       AI rewrites; RewriteTokens.swift says which links or tags one changed
  PostDraft.swift            draft + per-service validation
  CrossPostSession.swift     which services still need the draft, and what became of each send
  DraftStore.swift           keeps the draft and its picture for the next launch
  HTTP.swift                 transport seam + Graph API client
  Publishers.swift           Threads / Instagram publishers, X web intent, CrossPoster
  XPostTracker.swift         what became of a post made in x.com's composer
  Credentials.swift          Keychain credential store
  AccountSettings.swift      what is ready in Accounts and what is wrong; TypedValue.swift reads one
                             field, BucketPlace.swift finds where uploads go and are read
Sources/OhMyTweetDeck/       SwiftUI + WKWebView app
Tests/OhMyTweetDeckCoreTests/
scripts/build-app.sh         wraps the SwiftPM binary into a .app
scripts/notarize.sh          notarizes, staples and zips the Developer ID build
scripts/release.sh           publishes the GitHub Release for the Info.plist version
```

## Status and limits (v0.3)

- X posting drives x.com's page. The send-button selectors (`data-testid="tweetButton"`)
  come from x.com's DOM and can change. If the button is not found, the sheet asks you to
  press Post yourself, and "Mark as posted" records the result. The app presses Post only when the
  composer holds exactly your draft. X never says that a post went out, so the sheet reports
  *posted* when the draft leaves the composer after a press of Post, *failed* when it is still there,
  and *may have been posted* when the page does not show which, for example because you closed
  x.com's composer yourself. An
  attached image file is put into x.com's composer; an image given only as a URL is not.
- A post has one image, the one the composer shows: an attached file replaces an image URL typed before it.
  X takes only a file and Threads and Instagram only a URL, so one post with an image on X and on
  either of them needs the storage below.
- Instagram and Threads fetch images from a public URL. To attach a file for them, set up your own
  S3-compatible storage in Accounts; the app uploads the file there as a JPEG. The bucket must be
  public. The app cannot see that beforehand; when a service cannot use the picture, the composer gives
  the address to open.
- An AI server can be reached over plain `http://` only on your own network (`localhost`, `.local`, private
  addresses). macOS blocks it elsewhere, Tailscale's 100.x addresses included; use `https://` there.
- Threads/Instagram tokens are pasted manually; there is no OAuth flow or token refresh yet.
- Sign-in buttons that open a popup window (Google, Apple, Facebook) may not complete inside a
  column; use the site's own username/password login.
- Local builds are ad-hoc signed unless `OMT_SIGN_ID` is set. An ad-hoc identity changes with
  each rebuild, so macOS may ask again before such a build reads its Keychain items. Release
  builds (Developer ID) keep a stable identity.
- No license has been chosen yet. Code taken from others keeps its own license:
  Resources/ThirdPartyNotices.txt, also inside the app bundle.
