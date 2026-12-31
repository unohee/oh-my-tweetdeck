// Created: 2027-01-01
// Purpose: Keywords against the same word in another letter case, both ways round: 21 languages' words as capitals, titles, one word of a phrase in capitals and letters at random, every cased letter in every language macOS knows, and other words that differ in one mark.
// Dependencies: the sources run_app_probe.sh adds (only OhMyTweetDeckCore is used); no page, no network
// Test Status: manual, about 10 s after the build, seed 7
// Usage: testing/run_app_probe.sh testing/letter_case_probe_270101_v1.swift
import Foundation
import OhMyTweetDeckCore

let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

let words: [(language: String, words: [String])] = [
    ("en", ["giveaway", "affiliate link", "naïve"]), ("de", ["straße", "größe", "gewinnspiel", "maßnahme"]), ("fr", ["café", "œuvre", "gagné", "ça marche"]),
    ("es", ["ganancias", "año", "inversión"]), ("pt", ["promoção", "ação", "grátis"]), ("it", ["perché", "guadagno"]), ("nl", ["ijsland", "gratis"]),
    ("pl", ["zarób", "źródło", "łatwo"]), ("cs", ["výhra", "řešení", "příjem"]), ("hu", ["nyeremény", "őrült"]), ("vi", ["miễn phí", "kiếm tiền", "đầu tư"]),
    ("lt", ["dovana", "įdėti"]), ("ru", ["скидка", "заработок", "ёлка"]), ("uk", ["знижка", "їжа", "ґанок"]), ("hy", ["նվեր", "և"]), ("ka", ["საჩუქარი"]),
    ("el", ["φως", "δωρεάν", "κέρδος", "προσφορά", "ΐδιος", "Μάιος", "ρολόι"]), ("tr", ["indirim", "çekiliş", "kırmızı", "kazanç", "fırsat"]), ("az", ["pulsuz", "qazanc", "endirim"]),
    ("ko", ["무료 강의", "ai 수익"]), ("ja", ["ａｉ 副業"]),
]
let different = [("cafe", "café"), ("ποτέ", "πότε"), ("sık", "sik"), ("ano", "año"), ("год", "гот"), ("ai", "ａｉ"), ("ohne", "öhne")]

func finds(_ entry: String, _ text: String) -> Bool {
    let post = FeedPost(id: "1", handle: "7", text: "1 \(text) 2")
    return RuleEngine.evaluate(post, rules: FilterRules(handlePatterns: [], keywords: [entry], hookPhrases: [])).isHidden
}
struct Seeded: RandomNumberGenerator {
    var state: UInt64 = 7
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
var seeded = Seeded()
var right = 0, total = 0, printed = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    total += 1
    if ok { right += 1; return }
    printed += 1
    if printed <= 40 { print("  \(what())") }
}
func section(_ name: String, _ body: () -> Void) {
    let before = (right, total)
    body()
    print("\(name): \(right - before.0)/\(total - before.1)")
}
func both(_ language: String, _ a: String, _ b: String) {
    check(finds(a, b), "\(language): keyword \(a) does not find \(b)")
    check(finds(b, a), "\(language): keyword \(b) does not find \(a)")
}
section("capitals and titles") {
    for (language, words) in words {
        let locale = Locale(identifier: language)
        for word in words {
            both(language, word, word.uppercased(with: locale))
            both(language, word, word.capitalized(with: locale))
        }
    }
}
section("one word of a phrase in capitals") {
    for (language, words) in words {
        let locale = Locale(identifier: language)
        for (first, second) in zip(words, words.dropFirst()) {
            both(language, "\(first) \(second)", "\(first.uppercased(with: locale)) \(second)")
            both(language, "\(first) \(second)", "\(first) \(second.uppercased(with: locale))")
        }
    }
}
section("letters in capitals at random") {
    for (language, words) in words {
        let locale = Locale(identifier: language)
        for word in words {
            for _ in 0..<20 {
                both(language, word, word.map { Bool.random(using: &seeded) ? String($0).uppercased(with: locale) : String($0) }.joined())
            }
        }
    }
}
section("every cased letter in every language") {
    var pairs: Set<[String]> = []
    let locales = Set(Locale.availableIdentifiers.compactMap { Locale(identifier: $0).language.languageCode?.identifier }).map(Locale.init(identifier:))
    for value in UInt32(0)...0x10FFFF {
        guard let scalar = Unicode.Scalar(value), scalar.properties.isCased || scalar.properties.changesWhenUppercased || scalar.properties.changesWhenLowercased else { continue }
        let letter = String(scalar)
        for locale in locales {
            for other in [letter.uppercased(with: locale), letter.capitalized(with: locale), letter.lowercased(with: locale)] where other != letter {
                pairs.insert([letter, other])
            }
        }
    }
    for pair in pairs.sorted(by: { $0[0] < $1[0] }) { both(pair[0].unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "), pair[0], pair[1]) }
}
section("other words") {
    for (a, b) in different { check(!finds(a, b) && !finds(b, a), "\(a) and \(b) are taken for one word") }
}
print("letter case: \(right)/\(total) right")
exit(right == total ? 0 : 1)
