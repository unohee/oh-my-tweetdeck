#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run a link probe with the link code of this checkout: testing/run_probe.sh <probe.swift>
# Dependencies: swiftc, Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift, Sources/OhMyTweetDeck/ColumnWebView.swift
# Test Status: used for link_probe_270101_v2 and client_redirect_probe_270101_v1
set -e
sources=${0:A:h:h}/Sources
build=$(mktemp -d)
cp "$1" $build/main.swift
swiftc $build/main.swift $sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift $sources/OhMyTweetDeck/ColumnWebView.swift -o $build/probe
exec $build/probe
