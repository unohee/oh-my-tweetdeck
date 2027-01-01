// Created: 2027-01-01
// Purpose: time PostTokens on long hostile drafts (it runs on every keystroke, for every chosen service)
// Dependencies: Sources/OhMyTweetDeckCore/PostTokens.swift
// Test Status: passes; exits 1 when one draft takes over 100 ms
// Usage: d=$(mktemp -d) && cp testing/post_tokens_speed_270101_v1.swift $d/main.swift && swiftc -O Sources/OhMyTweetDeckCore/PostTokens.swift $d/main.swift -o $d/a && $d/a
import Foundation
var slow = 0
for (n, s) in [("a", "https://"+String(repeating:"a",count:10000)), ("dots", "https://"+String(repeating:"a.",count:5000)), ("www", String(repeating:"www.",count:2500)), ("http", String(repeating:"https://",count:1250)), ("at", String(repeating:"@a",count:5000)), ("hash", String(repeating:"#a",count:5000)), ("user", String(repeating:"https://a:b",count:900)), ("links", String(repeating:"https://e.com/a,",count:600)), ("commas", "https://e.com/"+String(repeating:",",count:10000)), ("한", String(repeating:"한글#태그@a ",count:900))] {
  let t = Date(); let r = (PostTokens.hashtagCount(in:s), PostTokens.mentionCount(in:s), PostTokens.uniqueLinks(in:s).count); let ms = Int(Date().timeIntervalSince(t)*1000)
  if ms > 100 { slow += 1 }; print(n, r, ms, "ms") }
print("post tokens: \(slow) of 10 drafts over 100 ms"); exit(slow == 0 ? 0 : 1)
