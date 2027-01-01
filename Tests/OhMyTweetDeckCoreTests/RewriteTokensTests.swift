import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct RewriteTokensTests {
    // MARK: Nothing to say

    @Test(arguments: [
        ["오늘 https://e.com/a?b=1&c=2 @jane #맥앱", "#맥앱 드디어 공개\n\n@jane https://e.com/a?b=1&c=2"],
        ["see https://e.com/a.", "see https://e.com/a!"], ["see e.com/a, now", "Now: e.com/a"],
        ["https://en.wikipedia.org/wiki/Swift_(bird)", "(https://en.wikipedia.org/wiki/Swift_(bird))"],
        ["https://e.com/a에서 봐", "「https://e.com/a」"], ["https://e.com/에서 봐", "https://e.com/ 에서 봐"],
        ["https://ko.wikipedia.org/wiki/한국입니다", "https://ko.wikipedia.org/wiki/한국 참고"],
        ["@jane님이", "@jane"], ["cc.@a.b_c", "@a.b_c."], ["@jane.Great work", "@jane. Great work"],
        ["#swift🎉", "#swift 🎉"], ["#a#b", "#b #a"], ["#a and #a", "#a"],
        ["mail hi@example.com", "hi@example.com"], ["C# is #1, Node.js too", "Node and C are number one"],
        ["It is done.Now rest", "It is done. Now rest"], ["#️⃣ AT&T &#39;", "AT&T"], ["plain", "words"],
        ["#\u{1112}\u{1161}\u{11AB}글", "#한글"],
    ])
    func whatWasKeptIsNotMentioned(pair: [String]) {
        #expect(RewriteTokens.changes(from: pair[0], to: pair[1]) == nil)
        #expect(RewriteTokens.changes(from: pair[1], to: pair[0]) == nil)
    }

    // MARK: Something to say

    @Test(arguments: [
        ("https://e.com/abc now", "https://e.com/abd now", "link changed: https://e.com/abc → https://e.com/abd"),
        ("https://e.com/p?utm_source=x", "https://e.com/p", "link changed: https://e.com/p?utm_source=x → https://e.com/p"),
        ("github.com/a/b", "gitlab.com/a/b", "link changed: github.com/a/b → gitlab.com/a/b"),
        ("e.com/a", "https://e.com/a", "link changed: e.com/a → https://e.com/a"),
        ("https://ko.wikipedia.org/wiki/한국", "https://ko.wikipedia.org/wiki/일본", "link changed: https://ko.wikipedia.org/wiki/한국 → https://ko.wikipedia.org/wiki/일본"),
        ("at https://e.com/a", "at [link]", "link lost: https://e.com/a"),
        ("https://e.com/a https://e.com/b", "no", "links lost: https://e.com/a, https://e.com/b"),
        ("read", "read https://e.com/more", "link added: https://e.com/more"),
        ("by @jane", "by Jane", "mention lost: @jane"), ("by @jane", "by @jan", "mention changed: @jane → @jan"),
        ("hi", "hi @jane", "mention added: @jane"), ("hi @jane", "hi jane@e.com", "mention lost: @jane"),
        ("#맥앱 나왔다", "#MacApp is out", "hashtag changed: #맥앱 → #MacApp"), ("#macOS", "#MacOS", "hashtag changed: #macOS → #MacOS"),
        ("hi", "hi #ad #ai", "hashtags added: #ad, #ai"), ("#swift", "#swiftlang", "hashtag changed: #swift → #swiftlang"),
        ("#a https://e.com/a @b", "nothing", "link lost: https://e.com/a · mention lost: @b · hashtag lost: #a"),
    ])
    func whatChangedIsNamed(draft: String, rewrite: String, said: String) {
        #expect(RewriteTokens.changes(from: draft, to: rewrite) == said)
    }

    @Test func onlyWhatIsStillWrongInTheCurrentTextIsNamed() {
        func said(_ current: String) -> String? {
            RewriteTokens.changes(from: "https://e.com/a @jane #swift", to: "https://e.com/b #ad #swift", in: current)
        }
        #expect(said("https://e.com/b #ad") == "link changed: https://e.com/a → https://e.com/b · mention lost: @jane · hashtag added: #ad")
        #expect(said("https://e.com/a https://e.com/b @jane") == "link added: https://e.com/b")
        #expect(said("@jane https://e.com/a #mine @bob https://e.com/c") == nil)
    }

    // MARK: Answers the model did not finish

    func rewrite(_ body: String) async throws -> String {
        let provider = AIProvider(kind: .ollama, baseURL: URL(string: "http://localhost:11434/v1")!, apiKey: nil, model: "m")
        return try await DraftAssistant(provider: provider, transport: ScriptedTransport([(200, body)])).rewrite("the post", .polish, limit: nil)
    }

    @Test(arguments: ["length", "model_length", "max_tokens", "content_filter", "error"], ["Half a po", ""])
    func aPartOfAPostIsNoRewrite(reason: String, content: String) async throws {
        let error = await #expect(throws: DraftAssistantError.self) {
            try await rewrite(#"{"choices":[{"finish_reason":"\#(reason)","message":{"content":"\#(content)"}}]}"#)
        }
        #expect(try #require(error).message.hasSuffix("Your text was not changed."))
    }

    @Test(arguments: [
        #"{"choices":[{"error":{"code":502,"message":"Provider disconnected"},"message":{"content":"Half a po"}}]}"#,
        #"{"error":{"message":"Provider disconnected"},"choices":[{"message":{"content":"Half a po"}}]}"#,
        #"{"error":"Provider disconnected"}"#,
    ])
    func theProvidersOwnWordIsPassedOn(body: String) async {
        await #expect(throws: DraftAssistantError(message: "The provider failed: Provider disconnected. Your text was not changed.")) { try await rewrite(body) }
    }

    @Test(arguments: [#""finish_reason":"stop""#, #""finish_reason":null"#, #""index":0"#, #""finish_reason":"eos_token""#, #""error":null"#])
    func aWholeAnswerIsUsed(field: String) async throws {
        #expect(try await rewrite(#"{"error":null,"choices":[{\#(field),"message":{"content":"The post.","refusal":null}}]}"#) == "The post.")
    }
}
