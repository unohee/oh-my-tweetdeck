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
let names = (0..<13).map { "account_\($0)_x" }
try filterStore.save(FilterRules(allowedHandles: Array(names[..<4]), blockedHandles: Array(names[4..<8]), keywords: Array(names[8..<12]), clef: ClefSettings(avoid: "account_12_x")))
let rules = Array(try Data(contentsOf: filterStore.fileURL))
let places = names.map { name -> Range<Int> in
    let quoted = Array("\"\(name)\"".utf8)
    let at = rules.indices.first { rules[$0...].starts(with: quoted) }!
    return at..<at + quoted.count
}
var kept = 0, withoutOriginal = 0
let marks = Array("[]{}\",:\\ x\n".utf8)
var damages: [(at: Int, bytes: [UInt8])] = []
for at in rules.indices {
    var bytes = rules
    bytes.remove(at: at)
    damages.append((at, bytes))
    for mark in marks {
        bytes = rules
        bytes.insert(mark, at: at)
        damages.append((at, bytes))
        bytes = rules
        bytes[at] = mark
        damages.append((at, bytes))
    }
}
for (at, bytes) in damages {
    try Data(bytes).write(to: filterStore.fileURL)
    let l = filterStore.load()
    let survivors = [Set(l.allowedHandles), Set(l.blockedHandles), Set(l.keywords), [l.clef.avoid]]
    if places.indices.allSatisfy({ places[$0].contains(at) || survivors[$0 / 4].contains(names[$0]) }) { kept += 1; continue }
    let folder = file.deletingLastPathComponent()
    try filterStore.save(l)
    let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("original") }
    if !copies.contains(where: { (try? Data(contentsOf: $0)) == Data(bytes) }) { withoutOriginal += 1 }
    for copy in copies { try FileManager.default.removeItem(at: copy) }
    if CommandLine.arguments.count > 1 { print("  ", String(decoding: bytes[max(0, at - 25)..<min(bytes.count, at + 25)], as: UTF8.self).debugDescription) }
}
var twice = 0, mixed = 0
for _ in 0..<50000 {
    var bytes = rules
    let hits = [Int.random(in: 0..<rules.count, using: &random), Int.random(in: 0..<rules.count, using: &random)].sorted()
    for at in hits { bytes[at] = marks.randomElement(using: &random)! }
    try Data(bytes).write(to: filterStore.fileURL)
    let l = filterStore.load()
    let survivors = [Set(l.allowedHandles), Set(l.blockedHandles), Set(l.keywords), [l.clef.avoid]]
    if places.indices.allSatisfy({ p in hits.contains(where: places[p].contains) || survivors[p / 4].contains(names[p]) }) { twice += 1 } else if CommandLine.arguments.count > 1 {
        print("  2x", hits.map { String(decoding: bytes[max(0, $0 - 22)..<min(bytes.count, $0 + 22)], as: UTF8.self).debugDescription }.joined(separator: "  |  "))
    }
    if !Set(l.allowedHandles).isDisjoint(with: names[4...]) || !Set(l.blockedHandles).isDisjoint(with: names[..<4]) { mixed += 1 }
}
print("  two damages at once: \(twice)/50000 kept every untouched entry, \(mixed) mixed the allow and block lists")
let headers = ["allowedHandles", "blockedHandles", "keywords", "avoid"].map { name -> Range<Int> in
    let quoted = Array("\"\(name)\"".utf8)
    let at = rules.indices.first { rules[$0...].starts(with: quoted) }!
    return at..<at + quoted.count + 4
}
var ranges = 0, swapped = 0
for _ in 0..<20000 {
    let at = Int.random(in: 0..<rules.count, using: &random)
    let end = min(rules.count, at + Int.random(in: 2...150, using: &random))
    var bytes = rules
    bytes.removeSubrange(at..<end)
    try Data(bytes).write(to: filterStore.fileURL)
    let l = filterStore.load()
    let survivors = [Set(l.allowedHandles), Set(l.blockedHandles), Set(l.keywords), [l.clef.avoid]]
    if !Set(l.allowedHandles).isDisjoint(with: names[4...]) { swapped += 1 }
    if places.indices.allSatisfy({ places[$0].overlaps(at..<end) || headers[$0 / 4].overlaps(at..<end) || survivors[$0 / 4].contains(names[$0]) }) {
        ranges += 1
    } else if CommandLine.arguments.count > 1 {
        print("  rg", String(decoding: rules[max(0, at - 22)..<at], as: UTF8.self).debugDescription, "|", String(decoding: rules[end..<min(rules.count, end + 40)], as: UTF8.self).debugDescription)
    }
}
print("  a range lost: \(ranges)/20000 kept every untouched entry of the lists still named, \(swapped) took other entries for allowed accounts")
print("damage: \(k + kept)/\(n + damages.count) files kept every untouched entry (filters.json \(kept)/\(damages.count), \(withoutOriginal) of the rest without a copy of the original)")
exit(k + kept == n + damages.count ? 0 : 1)
