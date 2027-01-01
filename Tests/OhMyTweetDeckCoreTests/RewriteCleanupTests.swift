import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct RewriteCleanupTests {
    func rewrite(_ draft: String, _ answer: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
        let provider = AIProvider(kind: .ollama, baseURL: URL(string: "http://localhost:11434/v1")!, apiKey: nil, model: "m")
        let transport = ScriptedTransport([(200, String(decoding: body, as: UTF8.self))])
        return try await DraftAssistant(provider: provider, transport: transport).rewrite(draft, .polish, limit: nil)
    }

    static let tags = [
        ["<think>", "</think>"], ["<Think>", "</THINK>"], ["<thinking>", "</thinking>"], ["<seed:think>", "</seed:think>"], ["<ifm|think_fast>", "</ifm|think_fast>"],
        ["[THINK]", "[/THINK]"], ["<|START_THINKING|>", "<|END_THINKING|>"], ["<|channel|>analysis<|message|>", "<|end|><|start|>assistant<|channel|>final<|message|>"],
    ]

    @Test(arguments: tags) func reasoningNeverComesAlong(_ tag: [String]) async throws {
        for answer in ["\(tag[0])\nhm\n\(tag[1])\n\nThe post.", "hm\n\(tag[1])\nThe post.", "The post.\n\(tag[0])hm", "\(tag[0])a \(tag[0]) and a \(tag[1]) b\(tag[1])The post.",
                       "\(tag[0])a\(tag[1])\(tag[0])b\(tag[1]) \"The post.\""] {
            #expect(try await rewrite("the post", answer) == "The post.")
        }
    }

    @Test(arguments: tags) func reasoningAloneIsAnError(_ tag: [String]) async {
        for answer in ["\(tag[0])\nOption 1: a post", "Option 1: a post\(tag[1])\n", "\(tag[0])hm\(tag[1])"] {
            await #expect(throws: DraftAssistantError.self) { try await rewrite("the post", answer) }
        }
    }

    @Test(arguments: ["", "\n", "\"\"", "“ ”"]) func anEmptyAnswerIsAnError(_ answer: String) async {
        await #expect(throws: DraftAssistantError.self) { try await rewrite("the post", answer) }
    }

    @Test(arguments: ["I love the <think> tag", "<think> is a tag", "Write <think>…</think>", "Never forget </think>"])
    func aTagOfTheDraftStays(_ post: String) async throws {
        for answer in [post, "<think>hm</think>\n\(post)", "hm</think>\(post)"] { #expect(try await rewrite(post, answer) == post) }
    }

    @Test func aTagInTheDraftIsNoExcuseForReasoning() async throws {
        await #expect(throws: DraftAssistantError.self) { try await rewrite("I love the <think> tag", "<think>The user wants") }
        #expect(try await rewrite("I love the <think> tag", "<think>hm</think>I love that tag") == "I love that tag")
    }

    @Test(arguments: [
        ["\"Be kind\"", "\"Be kind\""], ["“Be kind”", "\"Be kind\""], ["\"A\" and \"B\"", "\"A\" and \"B\""], ["a and b", "“A” and “B”"],
        ["\"안녕\"하고 \"잘가\"", "\"안녕\"하고 \"잘가\""], ["「A」 그리고 「B」", "「A」 그리고 「B」"], ["a b", "\"a\" b 「c」"],
        ["\"I love it\" said Bob on Monday", "\"Love it\""], ["'Tis the season, keep rocking", "'Tis the season, keep rockin'"], ["“I <3 it”", "“I <3 it”"],
    ])
    func marksOfThePostStay(_ draftAndPost: [String]) async throws {
        #expect(try await rewrite(draftAndPost[0], draftAndPost[1]) == draftAndPost[1])
    }

    @Test(arguments: [("\"", "\""), ("“", "”"), ("„", "“"), ("「", "」"), ("『", "』"), ("«", "»"), ("'", "'"), ("‘", "’")])
    func marksAroundTheAnswerGo(_ open: String, _ close: String) async throws {
        for post in ["It's ready, isn't it?", "그가 \"안녕\"하고 말했다", "\"A\" and \"B\" are out", "“Be kind”"] where !(open == "„" && post.contains("“")) {
            #expect(try await rewrite(post, "\(open) \(post)\(close)\n") == post)
        }
    }

    @Test func aModelThatRepeatsItselfIsHandledQuickly() async throws {
        let started = Date()
        let block = "<think>" + String(repeating: "The user wants a polish. ", count: 8) + "</think>"
        #expect(try await rewrite("a <think> \"b\"", String(repeating: block, count: 500) + "ok") == "ok")
        _ = try await rewrite("a", String(repeating: "\"", count: 10_000))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func inchesAreNotAQuotation() async throws {
        #expect(try await rewrite("a 6\" screen", "\"A 6\" screen\"") == "A 6\" screen")
    }
}
