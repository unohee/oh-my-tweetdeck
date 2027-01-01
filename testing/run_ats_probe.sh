#!/bin/zsh
# Created: 2027-01-01
# Purpose: Run ats_probe_270101_v1 in an app bundle that has the Info.plist of this checkout but an id of its own
# Dependencies: swiftc, python3 (serves one empty folder on port 18765 while the probe runs)
# Test Status: used for ats_probe_270101_v1
set -eu
here=${0:A:h}; build=$(mktemp -d); app=$build/Probe.app
mkdir -p $app/Contents/MacOS $build/empty
cp $here/../Resources/Info.plist $app/Contents/Info.plist
plutil -replace CFBundleIdentifier -string dev.unohee.OhMyTweetDeck.atsprobe $app/Contents/Info.plist
plutil -replace CFBundleExecutable -string probe $app/Contents/Info.plist
cp $here/ats_probe_270101_v1.swift $build/main.swift
swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name OhMyTweetDeckCore \
  $here/../Sources/OhMyTweetDeckCore/*.swift -o $build/libOhMyTweetDeckCore.a -emit-module-path $build/OhMyTweetDeckCore.swiftmodule
swiftc -swift-version 5 -I $build $build/main.swift $build/libOhMyTweetDeckCore.a -o $app/Contents/MacOS/probe
codesign -s - --force $app 2>/dev/null
python3 -m http.server 18765 --bind 127.0.0.1 --directory $build/empty >/dev/null 2>&1 &
server=$!; trap "kill $server" EXIT
sleep 1
# Reserved names and addresses stand for the public ones: https://www.rfc-editor.org/rfc/rfc2606, rfc5737, rfc3849
hosts=(localhost 127.0.0.1 127.1 0.1.2.3 omt-nas.local omt-nas.local. omt-nas LOCALHOST 192.168.255.9 10.255.255.1 172.16.255.1 172.31.255.1 169.254.9.9
  "[::1]" "[fd00::1]" "[fe80::1]" "[::ffff:192.168.255.9]"
  100.64.0.1 100.127.0.1 172.15.0.1 172.32.0.1 192.169.0.1 omt.localhost 203.0.113.9 "[2001:db8::1]" omt.lan omt.home.arpa omt.test model.omt.test)
$app/Contents/MacOS/probe http://$^hosts:18765/v1
