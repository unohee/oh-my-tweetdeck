#!/bin/zsh
# Created: 2027-01-01
# Purpose: Build and run testing/damage_probe_270101_v1.swift with the core sources of this checkout.
# Dependencies: swiftc
# Test Status: used for the durability milestone
set -e
root=${0:A:h:h}
build=$(mktemp -d)
cp $root/testing/damage_probe_270101_v1.swift $build/main.swift
swiftc $build/main.swift $root/Sources/OhMyTweetDeckCore/*.swift -o $build/probe
exec $build/probe "$@"
