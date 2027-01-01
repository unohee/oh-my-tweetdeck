// Created: 2027-01-01
// Purpose: how long the composer keeps saying what an AI rewrite changed: as long as it is true and not acted on,
//          and never over the result of a post
// Dependencies: testing/run_model_probe.sh; fake model and Graph API (URLProtocol), no network, nothing posted
// Test Status: prints k/N
import AppKit
import OhMyTweetDeckCore

final class Net: URLProtocol {
    nonisolated(unsafe) static var answer = "", status = 200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let model = request.url?.host == "model.invalid"
        let body: Any = model ? ["choices": [["message": ["content": Self.answer]]]] : ["error": ["message": "down", "code": 2]]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: model ? Self.status : 400, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body)); client?.urlProtocolDidFinishLoading(self)
    }
}
@MainActor func run() async {
    URLProtocol.registerClass(Net.self)
    let m = AppModel(store: ColumnStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("omt-\(UUID())/columns.json")),
                     credentials: InMemoryCredentialStore([.aiProvider: "custom", .aiBaseURL: "https://model.invalid/v1", .aiModel: "m", .threadsUserID: "1", .threadsAccessToken: "t"]))
    for s in m.targets where s != .threads { m.toggleTarget(s) }
    let draft = "look https://e.com/abc #swift", lost = "see #swift", said = "link lost: https://e.com/abc"
    func rewrite(_ answer: String, status: Int = 200, of text: String? = nil, again: Bool = false) async {
        if !again { m.draftText = ""; m.textBeforeRewrite = nil; m.draftText = text ?? draft }
        Net.answer = answer; Net.status = status
        m.rewrite(.polish)
        while m.isRewriting { try? await Task.sleep(for: .milliseconds(2)) }
    }
    var ok = 0, n = 0
    func check(_ name: String, _ holds: Bool) { n += 1; if holds { ok += 1 } else { print("  wrong: \(name) (text \(m.draftText.debugDescription), says \(m.rewriteError ?? "nothing"))") } }

    await rewrite(lost); check("said, with the rewrite in place", m.rewriteError == said && m.draftText == lost)
    m.draftText += " today"; check("still said after an unrelated edit", m.rewriteError == said)
    m.draftText += " https://e.com/abc"; check("gone once the link is back", m.rewriteError == nil)
    await rewrite(lost); m.undoRewrite(); check("gone after Undo, text back", m.rewriteError == nil && m.draftText == draft)
    await rewrite(lost); m.draftText = ""; check("gone with the draft", m.rewriteError == nil)
    await rewrite("x", status: 500); check("a failed rewrite is said, text kept", m.rewriteError != nil && m.draftText == draft)
    m.draftText += "!"; check("a failed rewrite is not said while the person writes on", m.rewriteError == nil)
    await rewrite(lost); check("posting is not blocked", m.canPost)
    m.post(); check("gone when Post is pressed", m.rewriteError == nil)
    while m.isPosting { try? await Task.sleep(for: .milliseconds(5)) }
    check("the post's own failure is what shows", m.rewriteError == nil && { if case .failed = m.outcomes[.threads] { return true } else { return false } }())
    await rewrite(lost); await rewrite("x", status: 500, again: true)
    check("a second rewrite that failed is said", m.rewriteError?.contains("500") == true && m.draftText == lost)
    m.draftText += "!"; check("and not said while the person writes on", m.rewriteError == nil)
    await rewrite("a b", of: "a https://e.com/1 b https://e.com/2"); check("both lost links named", m.rewriteError == "links lost: https://e.com/1, https://e.com/2")
    m.draftText += " https://e.com/1"; check("only the one still lost is named", m.rewriteError == "link lost: https://e.com/2")
    m.draftText += " #mine https://e.com/3"; check("what the person adds is not put on the rewrite", m.rewriteError == "link lost: https://e.com/2")
    await rewrite("see https://e.com/abd #swift"); check("changed", m.rewriteError == "link changed: https://e.com/abc → https://e.com/abd")
    m.draftText = "see https://e.com/abc #swift"; check("gone once corrected", m.rewriteError == nil)
    await rewrite("see https://e.com/abc #swift"); check("nothing said when all was kept", m.rewriteError == nil && m.draftText == "see https://e.com/abc #swift")
    print("rewrite_notice_probe: \(ok)/\(n)")
    exit(ok == n ? 0 : 1)
}
Task { @MainActor in await run() }
RunLoop.main.run()
