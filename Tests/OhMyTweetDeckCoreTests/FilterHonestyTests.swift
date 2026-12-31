import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct ClefAnswerTests {
    let post = FeedPost(id: "p", handle: "h", text: "t")

    func judge(_ answers: String, want: String = "") async -> (verdict: FeedVerdict, error: ClefError?) {
        let transport = ScriptedTransport([(200, "{\"answers\":\(answers)}")])
        return await ClefClassifier(settings: ClefSettings(enabled: true, want: want), transport: transport).classify(post)
    }

    @Test(arguments: ["1", "1.0", "1.0000", "0.9", "0.98765432109876543210", "9e-1"])
    func aHighProbabilityHides(_ number: String) async {
        let got = await judge("{\"avoid\":{\"noul\":\(number)}}")
        #expect(got.verdict.isHidden)
        #expect(got.error == nil)
    }

    @Test(arguments: ["0", "0.00", "-0.0", "1e-30", "0.7"])
    func aLowProbabilityShows(_ number: String) async {
        let got = await judge("{\"avoid\":{\"noul\":\(number)}}")
        #expect(got.verdict == .show)
        #expect(got.error == nil)
    }

    @Test(arguments: ["true", "false", "1.5", "7", "1e30", "1e999", "-0.5", "-1", "\"0.99\"", "null", "[0.99]", "{\"p\":0.99}", "NaN"])
    func anythingElseShowsThePostAndIsAnError(_ garbage: String) async {
        let got = await judge("{\"avoid\":{\"noul\":\(garbage)}}")
        #expect(got.verdict == .show)
        #expect(got.error != nil)
    }

    @Test(arguments: ["", #","want":{}"#, #","want":0.9"#, #","want":{"noul":true}"#, #","want":{"noul":null}"#, #","want":{"noul":7}"#, #","want":{"noul":"0.9"}"#])
    func anAskedWantWithoutAProbabilityIsAnError(_ want: String) async {
        let got = await judge(#"{"avoid":{"noul":0.99}\#(want)}"#, want: "audio DSP")
        #expect(got.verdict == .show)
        #expect(got.error != nil)
    }

    @Test(arguments: ["", #","want":{"noul":0.9}"#, #","want":{"noul":"garbage"}"#])
    func aWantNobodyAskedForIsIgnored(_ want: String) async {
        let got = await judge(#"{"avoid":{"noul":0.99}\#(want)}"#, want: " \n ")
        #expect(got.verdict == .hide(reason: "Clef 99%"))
        #expect(got.error == nil)
    }

    @Test func aWeakWantLeavesTheAvoidAnswer() async {
        let got = await judge(#"{"avoid":{"noul":0.9},"want":{"noul":0.4999}}"#, want: "audio DSP")
        #expect(got.verdict == .hide(reason: "Clef 90%"))
    }
}

@Suite struct ClefHealthTests {
    @Test(arguments: [
        (#"{"object":"list","data":[{"id":"clef-flash-4bit","object":"model"}]}"#, true),
        (#"{"data":[{"id":"qwen"},{"id":"mlx-community/Clef-Flash-4bit"}]}"#, true),
        (#"{"data":[{"object":"model"},{"id":7},{"id":"clef-flash"}]}"#, true),
        (#"{"data":[{"id":"llama","root":"/Users/me/dev/clef-flash/models/llama"}]}"#, false),
        (#"{"clef":[{"id":"llama"}],"data":[]}"#, false),
        (#"{"id":"clef-flash"}"#, false),
        (#"{"data":["clef-flash"]}"#, false),
        (#"[{"id":"clef-flash"}]"#, false),
        ("<!doctype html><title>Treble Clef</title>", false),
        ("", false),
    ])
    func onlyAListedModelIDCounts(_ body: String, _ up: Bool) async {
        let transport = ScriptedTransport([(200, body)])
        #expect(await ClefClassifier(settings: ClefSettings(), transport: transport).health() == up)
    }
}

@Suite struct LetterCaseTests {
    @Test(arguments: [("ΦΩΣ", "φως"), ("φως", "ΦΩΣ"), ("Straße", "STRASSE"), ("STRASSE", "straße"), ("CAFÉ", "cafe\u{301}"), ("κέρδος", "ΚΕΡΔΟΣ"), ("ΚΕΡΔΟΣ", "κέρδος"), ("kırmızı", "KIRMIZI"), ("İndirim", "indirim"), ("և", "ԵՎ"), ("Եվ", "և"), ("և", "ԵՒ"), ("ᾳ", "ΑΙ"), ("Μάιος", "ΜΑΙΟΣ"), ("Μάιος", "ΜΑΪΟΣ"), ("Ì", "i̇̀"),
                      ("δωρεάν μάθημα", "ΔΩΡΕΑΝ μάθημα"), ("ΔΩΡΕΑΝ μάθημα", "δωρεάν ΜΑΘΗΜΑ"), ("δωρεάν ai", "ΔΩΡΕΑΝ AI"), ("скидка", "СКИДКА"), ("무료 강의", "무료 강의".decomposedStringWithCanonicalMapping)])
    func keywordsMatchInAnyLetterCase(_ entry: String, _ text: String) {
        for rules in [FilterRules(keywords: [entry], hookPhrases: []), FilterRules(hookPhrases: [entry])] {
            #expect(RuleEngine.evaluate(FeedPost(id: "1", handle: "a", text: "1 \(text) 2"), rules: rules).isHidden)
        }
        let pattern = FilterRules(handlePatterns: [entry], hookPhrases: [])
        #expect(RuleEngine.evaluate(FeedPost(id: "1", handle: "7\(text)", text: ""), rules: pattern).isHidden)
    }

    @Test(arguments: [("cafe", "café"), ("ποτέ", "πότε"), ("sık", "sik"), ("sik", "sık"), ("ı", "i"), ("ai", "ＡＩ"), ("ß", "s"), ("ποτέ μου", "ΠΟΤΕ σου"), ("ου", "ով")])
    func differentLettersStayDifferent(_ entry: String, _ text: String) {
        #expect(RuleEngine.evaluate(FeedPost(id: "1", handle: "a", text: text), rules: FilterRules(keywords: [entry], hookPhrases: [])) == .show)
    }

    @Test func theReasonKeepsTheReadersSpelling() {
        let rules = FilterRules(keywords: [" Straße "], hookPhrases: [])
        #expect(RuleEngine.evaluate(FeedPost(id: "1", handle: "a", text: "HAUPTSTRASSE 1"), rules: rules) == .hide(reason: "keyword \"straße\""))
    }
}
