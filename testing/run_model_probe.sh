#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run a probe with the whole app model of this checkout: testing/run_model_probe.sh <probe.swift> [argument ...]
# Dependencies: swiftc; the probe runs with a bundle id and a home folder of its own, so it reads nothing of the person's app
# Test Status: used for draft_kill_probe_270101_v1
set -e
sources=${0:A:h:h}/Sources
build=$(mktemp -d)
mkdir $build/home
cp "$1" $build/main.swift
cat > $build/AppDelegate.swift <<'SWIFT'
import AppKit
final class AppDelegate: NSObject, NSApplicationDelegate { static var flushOnQuit: (@MainActor () async -> Void)? }
SWIFT
cat > $build/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.unohee.OhMyTweetDeck.modelprobe</string></dict></plist>
PLIST
app=(${(f)"$(ls $sources/OhMyTweetDeck/*.swift | grep -v -e OhMyTweetDeckApp.swift -e UpdateController.swift)"})
swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name OhMyTweetDeckCore \
  $sources/OhMyTweetDeckCore/*.swift -o $build/libOhMyTweetDeckCore.a -emit-module-path $build/OhMyTweetDeckCore.swiftmodule
swiftc -swift-version 5 -I $build $build/main.swift $build/AppDelegate.swift $app $build/libOhMyTweetDeckCore.a \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $build/Info.plist -o $build/probe
CFFIXED_USER_HOME=$build/home exec $build/probe "${@:2}"
