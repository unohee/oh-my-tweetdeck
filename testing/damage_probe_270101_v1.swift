// Created: 2027-01-01
// Purpose: Damage one place in a saved columns.json or filters.json and count the files whose untouched entries all survive.
// Dependencies: Sources/OhMyTweetDeckCore; writes only to a temporary folder
// Test Status: manual; exits 0 when no untouched entry is lost
// Usage: testing/run_damage_probe.sh
import Foundation

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
var random = Seeded(state: 19)
let file = FileManager.default.temporaryDirectory.appendingPathComponent("omt-damage-\(UUID().uuidString)/columns.json")
let store = ColumnStore(fileURL: file)
let deck = (0..<5).map { Column(service: Service.allCases[$0 % 4], feed: Feed(title: "Column \($0)", path: "/page\($0)?q=a&f=live")) }
try store.save(deck)
let original = Array(try Data(contentsOf: file))
var spans: [(id: UUID, range: Range<Int>)] = []
var start = 0
for (i, byte) in original.enumerated() where i > 0 {
    if byte == UInt8(ascii: "{"), original[i - 1] == UInt8(ascii: " "), original[i - 3] == UInt8(ascii: "\n") { start = i }
    if byte == UInt8(ascii: "}"), original[i - 3] == UInt8(ascii: "\n") { spans.append((UUID(), start..<i + 1)) }
}
precondition(spans.count == deck.count)
for i in spans.indices { spans[i].id = deck[i].id }

let kinds = ["byte changed", "byte lost", "byte added", "range lost", "cut off"]
var good = Array(repeating: 0, count: kinds.count), all = good
for i in 0..<5000 {
    let kind = i % kinds.count, at = Int.random(in: 0..<original.count, using: &random)
    var bytes = original, end = at + 1
    switch kind {
    case 0: bytes[at] = UInt8.random(in: 0x20...0x7E, using: &random)
    case 1: bytes.remove(at: at)
    case 2: bytes.insert("[]{}\",:\\ x".utf8.randomElement(using: &random)!, at: at)
    case 3: end = min(original.count, at + Int.random(in: 2...150, using: &random)); bytes.removeSubrange(at..<end)
    default: end = original.count; bytes = Array(bytes[..<at])
    }
    try Data(bytes).write(to: file)
    let survivors = Set(store.load().map(\.id))
    all[kind] += 1
    if spans.allSatisfy({ $0.range.overlaps(at..<end) || survivors.contains($0.id) }) { good[kind] += 1 }
}
for (kind, name) in kinds.enumerated() { print("  \(name): \(good[kind])/\(all[kind])") }
let k = good.reduce(0, +), n = all.reduce(0, +)
print("columns.json: \(k)/\(n) files kept every untouched column")

let filterStore = FilterRuleStore(fileURL: file.deletingLastPathComponent().appendingPathComponent("filters.json"))
let names = (0..<12).map { "account_\($0)_x" }
try filterStore.save(FilterRules(allowedHandles: Array(names[..<4]), blockedHandles: Array(names[4..<8]), keywords: Array(names[8...])))
let rules = Array(try Data(contentsOf: filterStore.fileURL))
let places = names.map { name -> Range<Int> in
    let quoted = Array("\"\(name)\"".utf8)
    let at = rules.indices.first { rules[$0...].starts(with: quoted) }!
    return at..<at + quoted.count
}
var kept = 0
for i in 0..<5000 {
    let at = Int.random(in: 0..<rules.count, using: &random)
    var bytes = rules
    switch i % 3 {
    case 0: bytes[at] = UInt8.random(in: 0x20...0x7E, using: &random)
    case 1: bytes.remove(at: at)
    default: bytes.insert("[]{}\",:\\ x".utf8.randomElement(using: &random)!, at: at)
    }
    try Data(bytes).write(to: filterStore.fileURL)
    let l = filterStore.load()
    let survivors = [Set(l.allowedHandles), Set(l.blockedHandles), Set(l.keywords)]
    if places.indices.allSatisfy({ places[$0].contains(at) || survivors[$0 / 4].contains(names[$0]) }) { kept += 1 }
}
print("damage: \(k + kept)/\(n + 5000) files kept every untouched entry (filters.json \(kept)/5000)")
exit(k + kept == n + 5000 ? 0 : 1)
