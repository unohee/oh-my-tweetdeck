// Created: 2027-01-01
// Purpose: Compare TextMetrics with twitter-text on many random texts, or time it on long drafts.
// Dependencies: node, twitter_text_270101_v1.js and the directory it needs, the Core sources named below
// Test Status: manual; exits 0 when every length agrees
// Usage: d=$(mktemp -d) && cp testing/x_length_fuzz_270101_v1.swift $d/main.swift && C=Sources/OhMyTweetDeckCore &&
//        swiftc -O $d/main.swift $C/TextMetrics.swift $C/XTextLength.swift $C/TwitterTextTables.swift $C/UnicodeNorm*.swift $C/Service.swift -o $d/fuzz
//        $d/fuzz <directory with node_modules> <texts per process> <first seed>
//        $d/fuzz <directory with node_modules> characters   (every character of planes 0 to 3 in 8 places)
//        $d/fuzz time
import Foundation

// JSONSerialization would drop a leading U+FEFF from the text.
struct Reference: Decodable {
    let text: String, length: Int
    init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        text = try pair.decode(String.self)
        length = try pair.decode(Int.self)
    }
}

let arguments = CommandLine.arguments
if arguments.count > 1, arguments[1] == "time" {
    let drafts: [(String, String)] = [
        ("280 letters with a link", String(repeating: "hello ", count: 40) + "https://example.com/a?b=c"),
        ("10,000 letters, no space", String(repeating: "a", count: 9_995) + ".com"),
        ("10,000 kanji, no space", String(repeating: "日", count: 9_995) + ".com"),
        ("10,000 dots and letters", String(repeating: "a.", count: 5_000)),
        ("10,000 open parentheses", "a.co/" + String(repeating: "(", count: 9_995)),
        ("10,000 links", String(repeating: "a.co ", count: 10_000)),
        ("10,000 emoji", String(repeating: "👨‍👩‍👧‍👦", count: 10_000)),
        ("one 4,000 letter host of links", String(repeating: "a.com한.", count: 700) + "com"),
    ]
    _ = TextMetrics.length(of: "a.com", for: .x)
    for (name, draft) in drafts {
        let start = ContinuousClock.now
        let length = TextMetrics.length(of: draft, for: .x)
        print("  \(name): \(ContinuousClock.now - start), length \(length)")
    }
    exit(0)
}

let everyCharacter = arguments[2] == "characters"
let count = everyCharacter ? 0x8000 : Int(arguments[2])!, first = everyCharacter ? 0 : Int(arguments[3])!
let script = "testing/twitter_text_270101_v1.js"
let results = NSLock()
var total = 0, wrong = 0, under = 0
DispatchQueue.concurrentPerform(iterations: 8) { worker in
    let node = Process(), pipe = Pipe()
    node.executableURL = URL(filePath: "/usr/bin/env")
    node.arguments = ["node", script, arguments[1]]
        + (everyCharacter ? ["characters", String(worker * count)] : ["fuzz", String(first + worker)]) + [String(count)]
    node.standardOutput = pipe
    try! node.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    node.waitUntilExit()
    for line in data.split(separator: 10) {
        guard let reference = try? JSONDecoder().decode(Reference.self, from: Data(line)) else { continue }
        let want = reference.length, got = TextMetrics.length(of: reference.text, for: .x)
        results.withLock {
            total += 1
            guard got != want else { return }
            wrong += 1
            if got < want { under += 1 }
            if wrong <= 10 { print("  want \(want) got \(got): \(String(decoding: line, as: UTF8.self).prefix(400))") }
        }
    }
}
print("x length: \(wrong) of \(total) differ from twitter-text, \(under) under-counted")
exit(total > 0 && wrong == 0 ? 0 : 1)
