// Created: 2027-01-01
// Purpose: links, mentions and hashtags in the notations people and models really use: one that only moves to another
//          place or gets other punctuation or particles must pass in silence, one that changed by a character must be named
// Dependencies: testing/run_core_probe.sh; whether a pair changed is known from how it is built, not from a link finder
// Test Status: every token in every pair of places (no sampling); prints k/N per kind and the first misses
import Foundation
import OhMyTweetDeckCore

let links = [
    "https://example.com", "https://example.com/", "http://example.com/a", "https://EXAMPLE.com/A/b", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
    "https://en.wikipedia.org/wiki/Swift_(bird)", "https://ko.wikipedia.org/wiki/한국", "https://ko.wikipedia.org/wiki/서울_(도시)", "https://ja.wikipedia.org/wiki/日本語",
    "https://fr.wikipedia.org/wiki/Café", "https://ru.wikipedia.org/wiki/Россия", "https://한국.kr/소개", "https://bücher.de/neu", "https://e.com/%ED%95%9C%EA%B5%AD",
    "https://example.com:8443/x", "https://user@example.com/x", "https://x.com/jack/status/20", "https://threads.net/@zuck/post/C8_x-1", "https://medium.com/@jane/a-b-c-9f",
    "https://e.com/search?q=한글&lang=ko", "https://e.com/a#한글", "https://e.com/a.html#sec-2.1", "https://e.com/a,b;c", "https://e.com/~jane/", "https://e.com/a--b__c",
    "https://e.com/?a[]=1&b=2", "https://docs.google.com/document/d/1aB_c-D/edit#gid=0", "www.example.com", "www.example.com/a?b=1", "example.com", "example.com/a/b?c=d#e",
    "github.com/apple/swift", "t.co/abc123", "naver.com", "example.co.kr/가격", "sub.domain.example.org/x", "https://github.com/a/b/compare/v1.0...v2.0", "https://e.com/a!b", "https://e.com/it's",
]
let mentions = ["@jane", "@jane_doe", "@a.b_c", "@_x_", "@9to5mac", "@Jane", "@x.y.z9"]
let hashtags = ["#swift", "#macOS26", "#맥앱", "#アプリ", "#新機能", "#café", "#2027년", "#build_in_public", "#привет", "#🎉", "#हिंदी", "#データ", "#한글ABC"]
// "|" is the token. All but the plain ones are what a model or a person puts around it.
let common = ["|", "see | now", "|.", "|!", "|?", "|,", "a\n|\nb", "“|”", "\"|\"", "「|」", "『|』", "(|)", "[|]", "|…", "|...", "|, and", "→ |", ": |", "- |", "*|*", "**|**", "보기: | 입니다", "|。", "|、そして", "|」", "'|'", "|;", "| 🎉", "<|>"]
let linkPlaces = common + ["|에서", "|를 보세요", "|입니다.", "|로", "|です", "|から", "[here](|)", "(여기: |)", "|🎉", "여기|", "`|`", "|)", "| — x", "|\u{200B}"]
let mentionPlaces = common + ["|님", "|님이", "|さん", "|의 글", "|'s post", "|: hi", "|🎉", "|/x", "cc.|", "|.Great"]
let hashtagPlaces = common + ["|🎉", "|/"]

var order: [String] = [], tally: [String: (n: Int, bad: Int)] = [:], misses: [String] = []
func check(_ name: String, _ draft: String, _ rewrite: String, changed: Bool) {
    if tally[name] == nil { order.append(name) }
    tally[name, default: (0, 0)].n += 1
    let said = RewriteTokens.changes(from: draft, to: rewrite)
    guard (said != nil) != changed else { return }
    tally[name]!.bad += 1
    if tally[name]!.bad <= (CommandLine.arguments.count > 1 ? 1000 : 6) { misses.append("  [\(name)] \(draft.debugDescription) -> \(rewrite.debugDescription): \(said ?? "nothing said")") }
}
func put(_ token: String, _ place: String) -> String { place.replacingOccurrences(of: "|", with: token) }
/// Other tokens one edit away: each letter or digit exchanged, and the last character gone.
func edits(_ token: String, from: Int) -> [String] {
    let c = Array(token)
    var out = c.indices.filter { $0 >= from && (c[$0].isLetter || c[$0].isNumber) && !(c[max(0, $0 - 2)..<$0].contains("%")) }.map { i -> String in
        var d = c; d[i] = c[i].isNumber ? (c[i] == "7" ? "4" : "7") : c[i].isASCII ? (c[i] == "k" ? "m" : "k") : c[i] == "가" ? "나" : "가"; return String(d)
    }
    if c.last!.isLetter || c.last!.isNumber, c.count > from + 2 { out.append(String(c.dropLast())) }
    return out
}
func host(_ l: String) -> Int { l.range(of: "://").map { l.distance(from: l.startIndex, to: $0.upperBound) } ?? 0 }
func tld(_ l: String) -> Bool { !l.dropFirst(host(l)).contains { "/?#".contains($0) } }

for (name, tokens, places) in [("link", links, linkPlaces), ("mention", mentions, mentionPlaces), ("hashtag", hashtags, hashtagPlaces)] {
    for t in tokens {
        // "…/wiki/고양이" is the cat or 고양 with a particle: nobody can tell, so such pairs are left out.
        let places = t.last!.isLetter && !t.last!.isASCII && t.last != "é" ? places.filter { !["|를 보세요", "|로"].contains($0) }
            : t == "#🎉" ? places.filter { $0 != "|🎉" } : places
        for a in places { for b in places { check("\(name) moved", put(t, a), put(t, b), changed: false) } }
        // Without a scheme, another letter in a top-level domain makes words of it, which the next check covers.
        let edited = name == "link" && tld(t) ? [] : edits(t, from: name == "link" ? t.firstIndex(of: "/").map { _ in host(t) }! : 1)
        for e in edited { for a in places { check("\(name) changed", put(t, a), put(e, a), changed: true); check("\(name) changed", put(t, a), put(e, places[0]), changed: true) } }
        for a in places { check("\(name) lost", "x " + put(t, a), "x y", changed: true); check("\(name) added", "x y", "x " + put(t, a), changed: true) }
        check("\(name) twice", "\(t) a \(t)", "a \(t)", changed: false)
    }
}
// Words that only look like one, re-spaced and re-cased the way a grammar fix does it.
for (a, b) in [("C# and F#", "F# or C#"), ("We're #1!", "We're number 1!"), ("v2.0.1 is out", "Version 2.0.1 is out"), ("Node.js", "node"), ("9 a.m.", "9 AM"), ("It is done.Now rest", "It is done. Now rest"),
               ("great.Today", "great. Today"), ("좋다.그리고", "좋다. 그리고"), ("50/50", "half"), ("e.g. this", "for example this"), ("hi@example.com", "mail hi@example.com"), ("a @ b", "a at b"), ("# Title", "Title"),
               ("AT&T", "ATT"), ("&#39;", "'"), ("and/or", "or"), ("...so", "so"), ("1.5x", "1.5 times"), ("U.S.A.", "the US"), ("3:30pm", "half past three"), ("https is good", "HTTPS is good"), ("www", "the web"),
               ("#️⃣ 1️⃣", "1"), ("J.K. Rowling", "JK Rowling"), ("ok.ok", "ok. ok"), ("끝.다음", "끝. 다음"), ("$5.00", "5 dollars"), ("@ 5pm", "at 5pm"), ("Mr.Smith", "Mr. Smith"), ("end.The", "end. The"), ("yes.I", "yes. I")] {
    check("no token", a, b, changed: false); check("no token", b, a, changed: false)
}
for (name, unit) in [("commas", ","), ("closers", ")"), ("openers", "("), ("hangul", "한"), ("dots", "a."), ("hashes", "#a"), ("ats", "@a."), ("links", "https://e.com/a "), ("bare links", "e.com/a "), ("slashes", "/")] {
    let long = "https://e.com/a" + String(repeating: unit, count: 10_000 / unit.count), start = Date()
    _ = RewriteTokens.changes(from: long, to: long + "x")
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    print("  10,000 characters of \(name): \(ms) ms")
    tally["fast enough", default: (0, 0)].n += 1
    if ms > 250 { tally["fast enough"]!.bad += 1 }
}
order.append("fast enough")
/// Scraps in any order: the comparison must not trap, and a text never differs from itself.
struct G: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
var g = G(s: 31)
let scraps = ["https://", "http:/", "www.", ".", "/", "//", "?", "#", "＃", "@", "＠", "(", ")", "[", "]", "e.com", "com", "한국", ".kr", "에서", "é", "e\u{301}", "🎉", "\u{200D}", "\u{FE0F}", " ", "\n", "_", "-", "%", "a", "A", "7", ":", ":80", "&", "=", "`", "'", "、", "\u{0}"]
for _ in 0..<20_000 {
    let text = (0..<Int.random(in: 1...9, using: &g)).map { _ in scraps.randomElement(using: &g)! }.joined()
    check("scraps", text, text, changed: false)
    _ = RewriteTokens.changes(from: text, to: String(text.reversed()))
}
misses.forEach { print($0) }
for name in order { print("  \(name): \(tally[name]!.n - tally[name]!.bad)/\(tally[name]!.n)") }
let n = tally.values.reduce(0) { $0 + $1.n }, bad = tally.values.reduce(0) { $0 + $1.bad }
print("rewrite_tokens_probe: \(n - bad)/\(n)")
exit(bad == 0 ? 0 : 1)
