// Created: 2027-01-01
// Purpose: The Threads filter on the live site as a signed-out visitor: header state, posts read, posts hidden by a rule for the first author's handle.
// Dependencies: WebKit, network (www.threads.com, read only), the sources run_app_probe.sh adds; a throwaway data store, no cookies, no keychain
// Test Status: manual, 10 to 20 s a page; the site decides what it shows, so nothing is asserted
// Usage: testing/run_app_probe.sh testing/threads_live_probe_270101_v1.swift [path ...]
import AppKit
import OhMyTweetDeckCore
import WebKit

let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

@MainActor func visit(_ path: String) async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omt-live-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let filter = FeedFilterController(store: FilterRuleStore(fileURL: folder.appendingPathComponent("filters.json")))
    filter.rules = FilterRules(handlePatterns: [], hookPhrases: [])
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    filter.install(in: config)
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 900), configuration: config)
    let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderBack(nil)
    let column = UUID()
    filter.attach(view, column: column)
    view.load(URLRequest(url: URL(string: "https://www.threads.com\(path)")!))
    func look(_ script: String) async -> String {
        (try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)) as? String ?? "no answer"
    }
    var posts = "", last = "", stable = 0
    let started = Date()
    while Date().timeIntervalSince(started) < 20, stable < 4 || posts.hasPrefix("0 ") {
        try? await Task.sleep(for: .seconds(1))
        posts = await look("const n = [...document.querySelectorAll('[data-pressable-container]')]; return n.filter(e => e.dataset.omtId).length + ' of ' + n.length + ' posts read'")
        stable = posts == last ? stable + 1 : 0
        last = posts
    }
    let before = filter.columns[column]?.status ?? "none"
    let author = await look("const a = document.querySelector('[data-omt-id] a[href*=\"/post/\"]'); return a ? decodeURIComponent(a.getAttribute('href').split('/')[1].slice(1)) : ''")
    if !author.isEmpty {
        filter.rules.blockedHandles = [author.uppercased()]
        try? await Task.sleep(for: .seconds(2))
    }
    let hidden = await look("return document.querySelectorAll('[data-omt-hidden]').length + ' hidden'")
    print("\(path) at \(view.url?.path ?? "?"): \(posts), header \(before), after blocking the first author \(hidden), header \(filter.columns[column]?.status ?? "none") \(filter.columns[column]?.hidden ?? 0)")
    filter.detach(column)
    window.close()
}

setvbuf(stdout, nil, _IONBF, 0)
NSApplication.shared.setActivationPolicy(.accessory)
Task {
    let paths = CommandLine.arguments.dropFirst()
    for path in paths.isEmpty ? ["/", "/search?q=photo", "/search", "/activity", "/@threads"] : Array(paths) { await visit(path) }
    exit(0)
}
NSApplication.shared.run()
