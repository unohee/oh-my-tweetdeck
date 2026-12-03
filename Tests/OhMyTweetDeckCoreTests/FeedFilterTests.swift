import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct RuleEngineTests {
    let post = FeedPost(id: "p1", handle: "@someone", text: "평범한 글입니다")

    @Test func handlePatternIsCaseInsensitive() {
        let p = FeedPost(id: "1", handle: "Growth.AI", text: "hi")
        #expect(RuleEngine.evaluate(p, rules: FilterRules()) == .hide(reason: "handle contains \".ai\""))
    }

    @Test func allowListWinsOverEveryRule() {
        var rules = FilterRules(allowedHandles: ["@Growth.ai"])
        rules.blockedHandles = ["growth.ai"]
        let p = FeedPost(id: "1", handle: "growth.ai", text: "저장해두세요")
        #expect(RuleEngine.evaluate(p, rules: rules) == .show)
    }

    @Test func hookPhraseAndKeyword() {
        let hook = FeedPost(id: "1", handle: "a", text: "이건 아무도 안 알려주는 비밀")
        #expect(RuleEngine.evaluate(hook, rules: FilterRules()).isHidden)
        let rules = FilterRules(keywords: ["Crypto"], hookPhrases: [])
        #expect(RuleEngine.evaluate(FeedPost(id: "2", handle: "b", text: "new crypto drop"), rules: rules)
                == .hide(reason: "keyword \"crypto\""))
    }

    @Test func blankEntriesNeverMatch() {
        let rules = FilterRules(handlePatterns: ["", "  "], keywords: [" "], hookPhrases: [])
        #expect(RuleEngine.evaluate(post, rules: rules) == .show)
    }

    @Test func modelStageOnlyWhenEnabled() {
        var rules = FilterRules()
        #expect(RuleEngine.evaluate(post, rules: rules) == .show)
        rules.clef.enabled = true
        #expect(RuleEngine.evaluate(post, rules: rules) == .needsModel)
        rules.enabled = false
        #expect(RuleEngine.evaluate(post, rules: rules) == .show)
    }

    @Test func blockNormalisesAndMovesOutOfAllowList() {
        var rules = FilterRules(allowedHandles: ["spam.bot"])
        rules.block("@Spam.Bot")
        rules.block("spam.bot")
        #expect(rules.blockedHandles == ["spam.bot"])
        #expect(rules.allowedHandles.isEmpty)
    }
}

@Suite struct FilterRuleStoreTests {
    func tempStore() -> FilterRuleStore {
        FilterRuleStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("filters.json"))
    }

    @Test func roundTrip() throws {
        let store = tempStore()
        var rules = FilterRules()
        rules.block("x.ai")
        rules.clef.enabled = true
        try store.save(rules)
        #expect(store.load() == rules)
    }

    @Test func missingOrCorruptFileGivesDefaults() throws {
        let store = tempStore()
        #expect(store.load() == FilterRules())
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.fileURL)
        #expect(store.load() == FilterRules())
    }

    @Test func partialFileKeepsDefaultsForMissingFields() throws {
        let store = tempStore()
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"blockedHandles":["a"]}"#.utf8).write(to: store.fileURL)
        let rules = store.load()
        #expect(rules.blockedHandles == ["a"])
        #expect(rules.handlePatterns == [".ai"])
        #expect(rules.clef == ClefSettings())
    }
}

@Suite struct VerdictCacheTests {
    @Test func evictsOldestBeyondCapacity() {
        var cache = VerdictCache(capacity: 2)
        cache.set("a", .show)
        cache.set("b", .hide(reason: "r"))
        cache.set("a", .hide(reason: "again"))   // update keeps insertion order
        cache.set("c", .show)
        #expect(cache.get("a") == nil)
        #expect(cache.get("b") == .hide(reason: "r"))
        #expect(cache.count == 2)
    }

    @Test func cacheKeyFallsBackToHandleAndText() {
        #expect(FeedPost(id: "abc", handle: "h", text: "t").cacheKey == "abc")
        let a = FeedPost(id: "", handle: "H", text: "t"), b = FeedPost(id: "", handle: "h", text: "t")
        #expect(a.cacheKey == b.cacheKey)
    }
}

@Suite struct ClefClassifierTests {
    let post = FeedPost(id: "p", handle: "growth", text: "월 천 버는 법 알려드림")

    func classifier(_ responses: [(Int, String)], want: String = "") -> (ClefClassifier, ScriptedTransport) {
        let t = ScriptedTransport(responses)
        return (ClefClassifier(settings: ClefSettings(enabled: true, want: want), transport: t), t)
    }

    @Test func requestShape() async throws {
        let (c, t) = classifier([(200, #"{"answers":{"avoid":{"noul":0.9}}}"#)], want: "audio DSP")
        _ = await c.classify(post)
        let req = try #require(t.requests.first)
        #expect(req.url?.absoluteString == "http://127.0.0.1:8765/v1/systemone")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["model"] as? String == "clef-flash")
        #expect((body["state"] as? String)?.contains("@growth") == true)
        let questions = try #require(body["questions"] as? [String: [String: String]])
        #expect(questions["avoid"]?["type"] == "noul")
        #expect(questions["want"]?["instructions"]?.contains("audio DSP") == true)
    }

    @Test func thresholdBoundary() async {
        let (hi, _) = classifier([(200, #"{"answers":{"avoid":{"noul":0.75}}}"#)])
        #expect(await hi.classify(post).verdict == .hide(reason: "Clef 75%"))
        let (lo, _) = classifier([(200, #"{"answers":{"avoid":{"noul":0.7499}}}"#)])
        #expect(await lo.classify(post).verdict == .show)
    }

    @Test func strongWantOverridesAvoid() async {
        let (c, _) = classifier([(200, #"{"answers":{"avoid":{"noul":0.95},"want":{"noul":0.6}}}"#)], want: "x")
        #expect(await c.classify(post).verdict == .show)
    }

    @Test func failuresShowThePost() async {
        for response in [(500, "{}"), (200, "not json"), (200, #"{"answers":{}}"#)] {
            let (c, _) = classifier([response])
            let result = await c.classify(post)
            #expect(result.verdict == .show)
            #expect(result.error != nil)
        }
    }

    @Test func longTextIsTruncated() {
        let c = ClefClassifier(settings: ClefSettings(), transport: ScriptedTransport([]))
        let body = c.requestBody(for: FeedPost(id: "", handle: "h", text: String(repeating: "가", count: 5000)))
        #expect((body["state"] as? String)!.count < ClefClassifier.maxTextLength + 100)
    }

    @Test func healthNeedsAClefModel() async {
        let other = ClefClassifier(settings: ClefSettings(), transport: ScriptedTransport([(200, #"{"status":"ok"}"#)]))
        #expect(await other.health() == false)
        let t = ScriptedTransport([(200, #"{"data":[{"id":"clef-flash"}]}"#)])
        #expect(await ClefClassifier(settings: ClefSettings(), transport: t).health())
        #expect(t.requests.first?.url?.path == "/v1/models")
    }

    @Test func invalidURLIsAnError() async {
        let c = ClefClassifier(settings: ClefSettings(baseURL: "localhost:8000"), transport: ScriptedTransport([]))
        #expect(await c.classify(post).error == ClefError(message: "Invalid Clef server URL"))
        #expect(await c.health() == false)
    }
}
