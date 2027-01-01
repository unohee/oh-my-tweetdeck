#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run a probe with the public API of OhMyTweetDeckCore of this checkout: testing/run_core_probe.sh <probe.swift> [argument ...]
# Dependencies: swiftc, Sources/OhMyTweetDeckCore
# Test Status: used for rewrite_tokens_probe_270101_v1
set -e
sources=${0:A:h:h}/Sources
build=$(mktemp -d)
cp "$1" $build/main.swift
swiftc -O -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name OhMyTweetDeckCore \
  $sources/OhMyTweetDeckCore/*.swift -o $build/libOhMyTweetDeckCore.a -emit-module-path $build/OhMyTweetDeckCore.swiftmodule
swiftc -swift-version 5 -I $build $build/main.swift $build/libOhMyTweetDeckCore.a -o $build/probe
exec $build/probe "${@:2}"
