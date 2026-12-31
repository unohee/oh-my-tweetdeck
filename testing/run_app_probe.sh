#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run a probe with the web column code of this checkout: testing/run_app_probe.sh <probe.swift>
# Dependencies: swiftc, Sources/OhMyTweetDeckCore, the four app files below; the probe supplies bundleID and CookieVault
# Test Status: used for column_recovery_probe_270101_v1
set -e
sources=${0:A:h:h}/Sources
build=$(mktemp -d)
cp "$1" $build/main.swift
swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name OhMyTweetDeckCore \
  $sources/OhMyTweetDeckCore/*.swift -o $build/libOhMyTweetDeckCore.a -emit-module-path $build/OhMyTweetDeckCore.swiftmodule
swiftc -swift-version 5 -I $build $build/main.swift \
  $sources/OhMyTweetDeck/{WebColumn,FeedFilterController,ThreadsFilterScript,AdBlockScript}.swift \
  $build/libOhMyTweetDeckCore.a -o $build/probe
exec $build/probe "${@:2}"
