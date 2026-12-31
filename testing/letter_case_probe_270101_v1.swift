// Created: 2027-01-01
// Purpose: Keywords against the same word as its own language writes it in capitals and as a title, both ways round, and against other words that differ in one mark.
// Dependencies: the sources run_app_probe.sh adds (only OhMyTweetDeckCore is used); no page, no network
// Test Status: manual, about 1 s after the build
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
    ("el", ["φως", "δωρεάν", "κέρδος", "προσφορά", "ΐδιος"]), ("tr", ["indirim", "çekiliş", "kırmızı", "kazanç", "fırsat"]), ("az", ["pulsuz", "qazanc", "endirim"]),
    ("ko", ["무료 강의", "ai 수익"]), ("ja", ["ａｉ 副業"]),
]
let different = [("cafe", "café"), ("ποτέ", "πότε"), ("sık", "sik"), ("ano", "año"), ("год", "гот"), ("ai", "ａｉ"), ("ohne", "öhne")]

func finds(_ entry: String, _ text: String) -> Bool {
    let post = FeedPost(id: "1", handle: "7", text: "1 \(text) 2")
    return RuleEngine.evaluate(post, rules: FilterRules(handlePatterns: [], keywords: [entry], hookPhrases: [])).isHidden
}
var right = 0, total = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    total += 1
    if ok { right += 1 } else { print("  \(what())") }
}
for (language, words) in words {
    let locale = Locale(identifier: language)
    for word in words {
        for other in [word.uppercased(with: locale), word.capitalized(with: locale)] {
            check(finds(word, other), "\(language): keyword \(word) does not find \(other)")
            check(finds(other, word), "\(language): keyword \(other) does not find \(word)")
        }
    }
}
for (a, b) in different { check(!finds(a, b) && !finds(b, a), "\(a) and \(b) are taken for one word") }
print("letter case across \(words.count) languages: \(right)/\(total) right")
exit(right == total ? 0 : 1)
