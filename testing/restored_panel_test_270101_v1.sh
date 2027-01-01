#!/bin/zsh
# Created: 2027-01-01
# Purpose: Launch an isolated copy of build/OhMyTweetDeck.app with a saved draft N times and count the launches whose compose panel is docked on the deck; then once without a draft
# Dependencies: scripts/build-app.sh debug first, a logged-in desktop session; the copy has its own bundle id, support folder and keychain item, removed at the end
# Test Status: used for the draft that outlives the app; nothing is posted (the copy has no accounts)
set -e
root=${0:A:h:h}; runs=${1:-10}; id=dev.unohee.OhMyTweetDeck.panelcheck
dir=$(mktemp -d); app=$dir/PanelCheck.app; support="$HOME/Library/Application Support/$id"
cp -R $root/build/OhMyTweetDeck.app $app
plutil -replace CFBundleIdentifier -string $id $app/Contents/Info.plist
plutil -remove SUFeedURL $app/Contents/Info.plist
codesign --force --deep -s - $app 2>/dev/null
cat > $dir/main.swift <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int(CommandLine.arguments[1])!
let frames = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]])
    .filter { $0[kCGWindowOwnerPID as String] as? Int == pid }.compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }
let panel = frames.firstIndex { $0.height == 187 }, deck = frames.firstIndex { $0.height > 400 }
guard let deck else { print("no deck"); exit(0) }
guard let panel else { print("no panel"); exit(0) }
let docked = abs(frames[panel].midX - frames[deck].midX) < 2 && abs(frames[deck].maxY - frames[panel].maxY - 29) < 2
print(docked && panel < deck ? "docked" : "misplaced \(frames)")
SWIFT
swiftc $dir/main.swift -o $dir/look
mkdir -p $support
launch() {
  open -n $app; sleep 5
  pid=$(pgrep -f $app/Contents/MacOS); $dir/look $pid
  kill -9 $pid; sleep 1
}
ok=0
for n in $(seq $runs); do
  print -r -- '{"text":"never sent","imageAddress":"","targets":["x"],"results":{}}' > $support/draft.json
  seen=$(launch); print "  launch $n: $seen"
  [ "$seen" = docked ] && ok=$((ok + 1))
done
rm -f $support/draft.json
print "  without a draft: $(launch)"
security delete-generic-password -s $id >/dev/null 2>&1 || true
mv $support $dir/support
print "restored_panel_test: $ok/$runs"
[ $ok = $runs ]
