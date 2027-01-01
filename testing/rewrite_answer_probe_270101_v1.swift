// Created: 2027-01-01
// Purpose: What of a model's answer reaches the composer: every known reasoning tag with either end missing, drafts that hold such a tag themselves, and quotation marks of the model, of the post and of both.
// Dependencies: OhMyTweetDeckCore through run_app_probe.sh; a scripted transport, no network, no keychain
// Test Status: manual, about 2 s after the build
// Usage: testing/run_app_probe.sh testing/rewrite_answer_probe_270101_v1.swift
import Foundation
import OhMyTweetDeckCore

let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

struct Scripted: HTTPTransport {
    let content: String
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

var right = 0, total = 0
/// `nil` for an answer that holds no post: it has to be an error, never text and never silence.
@MainActor func expect(_ name: String, draft: String, answer: String, _ wanted: String?) async {
    let provider = AIProvider(kind: .custom, baseURL: URL(string: "https://model.invalid/v1")!, apiKey: nil, model: "m")
    let got = try? await DraftAssistant(provider: provider, transport: Scripted(content: answer)).rewrite(draft, .polish, limit: nil)
    total += 1
    if got == wanted { right += 1 } else { print("  \(name): \(answer.debugDescription) gives \(got?.debugDescription ?? "an error"), should be \(wanted?.debugDescription ?? "an error")") }
}
@MainActor func section(_ name: String, _ body: @MainActor () async -> Void) async {
    let before = (right, total)
    await body()
    print("\(name): \(right - before.0)/\(total - before.1)")
}

let tags = [
    ("<think>", "</think>"), ("<THINK>", "</THINK>"), ("<thinking>", "</thinking>"), ("<seed:think>", "</seed:think>"), ("<mm:think>", "</mm:think>"),
    ("<ifm|think_fast>", "</ifm|think_fast>"), ("<think:abc>", "</think:abc>"), ("[THINK]", "[/THINK]"), ("<|START_THINKING|>", "<|END_THINKING|>"),
    ("<|channel|>analysis<|message|>", "<|end|><|start|>assistant<|channel|>final<|message|>"),
]
let posts = [
    "Shipping today.", "오늘 출시했다 🎉\n\nhttps://example.com/a?b=c&d=1 @someone #swift", "\"Dune\" and \"Emma\" are out", "\"안녕\"하고 \"잘가\"",
    "I <3 this: a < b > c", "He said \"hi\"", "“One” or “two”", "생각(think)이 많다",
]
let thought = "The user wants a polish. Option 1: \"Short one\"\n\nOption 2: \"Longer one\""

await section("reasoning in every known tag") {
    for (open, close) in tags {
        for post in posts {
            for gap in ["", "\n", "\n\n"] {
                await expect("closed", draft: post, answer: open + thought + close + gap + post, post)
                await expect("opening tag missing", draft: post, answer: thought + close + gap + post, post)
            }
            await expect("two blocks", draft: post, answer: "\(open)\(thought)\(close)\n\(open)\(close)\n\(post)", post)
            await expect("block after the post", draft: post, answer: "\(post)\n\(open)\(thought)\(close)", post)
            await expect("unfinished block after the post", draft: post, answer: "\(post)\n\(open)\(thought)", post)
            await expect("reasoning that names its tags", draft: post, answer: "\(open)I am inside \(open) and must write \(close) first. \(thought)\(close)\n\(post)", post)
        }
        for draft in posts + ["I think so"] {
            await expect("closing tag missing", draft: draft, answer: open + thought, nil)
            await expect("closing tag missing, opening on its own line", draft: draft, answer: "\n\(open)\n\(thought)\n\n", nil)
            await expect("nothing after it", draft: draft, answer: open + thought + close + "\n", nil)
            await expect("nothing after it, opening tag missing", draft: draft, answer: thought + close, nil)
        }
    }
}
await section("a draft that holds the tag itself") {
    for (open, close) in tags.dropLast() {
        for post in ["I love the \(open) tag", "\(open) is a tag", "Wrap it in \(open)…\(close), always", "Never forget \(close)", "\(open)hm\(close) is all it says"] {
            await expect("plain", draft: post, answer: post, post)
            await expect("closed", draft: post, answer: "\(open)\(thought)\(close)\n\(post)", post)
            await expect("opening tag missing", draft: post, answer: "\(thought)\(close)\n\(post)", post)
        }
        let draft = "I love the \(open) tag"
        await expect("closing tag missing", draft: draft, answer: open + thought, nil)
        await expect("tag gone from the post", draft: draft, answer: "\(open)\(thought)\(close)\nI love that tag", "I love that tag")
    }
}

let marks = [("\"", "\""), ("“", "”"), ("„", "“"), ("「", "」"), ("『", "』"), ("«", "»"), ("'", "'"), ("‘", "’")]
await section("marks the model put around the answer") {
    for (open, close) in marks {
        for post in ["Shipping today.", "오늘 출시했다 🎉", "It's ready, isn't it?", "It’s 5 o’clock", "one\n\ntwo", "3 < 4"] {
            await expect("plain post", draft: post, answer: open + post + close, post)
            await expect("with spaces", draft: post, answer: "\n\(open) \(post) \(close)\n", post)
            await expect("after reasoning", draft: post, answer: "<think>\(thought)</think>\n\(open)\(post)\(close)", post)
        }
        for (other, end) in marks where other != open && !(open == "„" && other == "“") && !(other == "'" || other == "‘") {
            let post = "He said \(other)hi\(end) to me"
            await expect("a quotation inside", draft: post, answer: open + post + close, post)
            let whole = "\(other)Be kind\(end)"
            await expect("around a quoted post", draft: whole, answer: open + whole + close, whole)
        }
        if open != "'", open != "‘" {
            for post in ["He said \(open)hi\(close) to me", "\(open)Dune\(close) and \(open)Emma\(close) are out", "\(open)Dune\(close) and \(open)Emma\(close)", "그가 \(open)안녕\(close)하고 말했다"] {
                await expect("the same marks inside", draft: post, answer: open + post + close, post)
            }
        }
    }
    await expect("inches", draft: "a 6\" screen", answer: "\"A 6\" screen\"", "A 6\" screen")
    await expect("two kinds", draft: "hi there", answer: "“\"Hi there\"”", "Hi there")
}
await section("marks of the post") {
    for (open, close) in marks {
        func q(_ s: String) -> String { open + s + close }
        for post in [q("Be kind"), "\(q("A")) and \(q("B"))", "\(q("안녕"))하고 \(q("잘가"))", "\(q("A")), \(q("B")), \(q("C"))", "\(q("A")) said \(q("B")) to \(q("C"))", "\(q("Hi")) she said", "She said \(q("hi"))", q("one\n\ntwo"), "\(q("15"))\(q("16"))"] {
            await expect("kept as drafted", draft: post, answer: post, post)
            await expect("after reasoning", draft: post, answer: "\(thought)</think>\n\(post)", post)
        }
        await expect("quotations the model wrote anew", draft: "yes and no", answer: "\(q("Yes")) and \(q("no"))", "\(q("Yes")) and \(q("no"))")
        await expect("the quotation is what is left", draft: "\(q("I love it")) said Bob on Monday", answer: q("I love it"), q("I love it"))
        await expect("the quotation is what is left, reworded", draft: "\(q("I love it")) said Bob on Monday", answer: q("Love it"), q("Love it"))
        await expect("reworded inside its marks", draft: q("Be kind to all"), answer: q("Be kind to everyone"), q("Be kind to everyone"))
    }
    await expect("other marks for the same quotation", draft: "“Be kind”", answer: "\"Be kind\"", "\"Be kind\"")
    await expect("a mark of each kind", draft: "a b", answer: "\"a\" b 「c」", "\"a\" b 「c」")
    await expect("clipped words", draft: "'Tis the season, keep rockin'", answer: "'Tis the season, keep rockin'", "'Tis the season, keep rockin'")
    await expect("clipped words, one new", draft: "'Tis the season, keep rocking", answer: "'Tis the season, keep rockin'", "'Tis the season, keep rockin'")
    await expect("one quotation over two paragraphs", draft: "\"One\n\n\"two\"", answer: "\"One\n\n\"two\"", "\"One\n\n\"two\"")
}
await section("no post at all") {
    for answer in ["", " \n", "\"\"", "“”", "<think></think>", "<think>", "</think>"] {
        await expect("empty", draft: "hello", answer: answer, nil)
    }
}
print("rewrite answers: \(right)/\(total) right")
exit(right == total ? 0 : 1)
