#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run a link probe with the routing code of this checkout: testing/run_probe.sh <probe.swift>
# Dependencies: swiftc, Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift
# Test Status: used for link_probe_270101_v2 and client_redirect_probe_270101_v1
set -e
core=${0:A:h:h}/Sources/OhMyTweetDeckCore
build=$(mktemp -d)
cp "$1" $build/main.swift
swiftc $build/main.swift $core/{LinkPolicy,Service}.swift -o $build/probe
exec $build/probe
