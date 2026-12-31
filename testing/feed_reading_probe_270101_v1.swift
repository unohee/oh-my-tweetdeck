// Created: 2027-01-01
// Purpose: What the Threads filter does with posts it cannot read: eight broken markups on a fresh page, in a reused node, beside a readable post and after it recovers, handles whose link holds a stray %, and posts whose link reads but whose text does not.
// Dependencies: WebKit, the sources run_app_probe.sh adds; simulated www.threads.com pages, no network, no cookies, no keychain
// Test Status: manual, about 20 s; 45/48, the three textless markups are a known gap
// Usage: testing/run_app_probe.sh testing/feed_reading_probe_270101_v1.swift
import AppKit
import OhMyTweetDeckCore
import WebKit

let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

let spam = "<span dir=\"auto\">a giveaway today</span>"
func post(_ handle: String, _ id: String, _ body: String = spam) -> String {
    "<a href=\"/@\(handle)/post/\(id)\"><time><span dir=\"auto\">3h</span></time></a><p>\(body)</p>"
}
func link(_ href: String) -> String { "<a href=\"\(href)\"><time>3h</time></a><p>\(spam)</p>" }
let unreadable = [
    ("no link", "<time>3h</time><p>\(spam)</p>"), ("/p/ address", link("/@walker/p/X1")), ("/t/ address", link("/t/X1")),
    ("no handle", link("/post/X1")), ("no id", link("/@walker/post/")), ("another site's address", link("https://example.com/post/X1")),
    ("nothing in it", ""), ("button for a link", "<button data-href=\"/@walker/post/X1\"><time>3h</time></button><p>\(spam)</p>"),
]
let textless = [
    ("text in a span without dir", "<span>a giveaway today</span>"), ("text in a div", "<div dir=\"auto\">a giveaway today</div>"),
    ("text in a paragraph", "a giveaway today"),
]

@MainActor final class Page: NSObject, WKNavigationDelegate {
    static var folders: [URL] = []
    let filter: FeedFilterController
    let view: WKWebView
    let window: NSWindow
    let column = UUID()
    private var loaded: CheckedContinuation<Void, Never>?

    override init() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omt-reading-\(UUID().uuidString)")
        Self.folders.append(folder)
        filter = FeedFilterController(store: FilterRuleStore(fileURL: folder.appendingPathComponent("filters.json")))
        filter.rules = FilterRules(blockedHandles: ["50%off"], keywords: ["giveaway"], hookPhrases: [])
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        filter.install(in: config)
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 700), configuration: config)
        window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.contentView = view
        let still = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if view.responds(to: still) {
            typealias Set = @convention(c) (NSObject, Selector, Bool) -> Void
            unsafeBitCast(view.method(for: still), to: Set.self)(view, still, false)
        }
        window.orderBack(nil)
        view.navigationDelegate = self
        filter.attach(view, column: column)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }

    func load(_ posts: [String]) async {
        let nodes = posts.map { "<div data-pressable-container>\($0)</div>" }.joined()
        await withCheckedContinuation { c in
            loaded = c
            view.loadSimulatedRequest(URLRequest(url: URL(string: "https://www.threads.com/")!), responseHTML: "<!doctype html><meta charset=utf-8><body>\(nodes)")
        }
    }
    func refill(_ index: Int, _ html: String) async {
        _ = try? await view.callAsyncJavaScript("document.querySelectorAll('[data-pressable-container]')[i].innerHTML = html", arguments: ["i": index, "html": html], in: nil, contentWorld: .page)
    }
    /// `x` for a collapsed post, `o` for a shown one, then the header.
    func look() async -> String {
        let nodes = (try? await view.callAsyncJavaScript(
            "return [...document.querySelectorAll('[data-pressable-container]')].map(e => e.children.length && [...e.children].every(c => !c.getClientRects().length) ? 'x' : 'o').join('')",
            arguments: [:], in: nil, contentWorld: .page)) as? String ?? "?"
        return "\(nodes) \(filter.columns[column]?.status ?? "none")"
    }
    func close() { filter.detach(column); window.close() }
}

@MainActor var right = 0, total = 0
@MainActor func expect(_ page: Page, _ wanted: String, _ name: String) async {
    var seen = ""
    let started = Date()
    repeat {
        try? await Task.sleep(for: .milliseconds(60))
        seen = await page.look()
    } while seen != wanted && Date().timeIntervalSince(started) < 1.5
    // A right answer has to stay.
    if seen == wanted { try? await Task.sleep(for: .milliseconds(150)); seen = await page.look() }
    total += 1
    if seen == wanted { right += 1 } else { print("  \(name): \(seen), should be \(wanted)") }
}

@MainActor func run() async {
    for (name, html) in unreadable {
        let fresh = Page()
        await fresh.load([html, html])
        await expect(fresh, "oo inactive", "\(name), fresh page")
        fresh.close()

        let reused = Page()
        await reused.load([post("walker", "A1"), post("runner", "A2")])
        await expect(reused, "xx active", "\(name), before")
        await reused.refill(0, html)
        await expect(reused, "ox active", "\(name), in one reused node")
        await reused.refill(1, html)
        await expect(reused, "oo inactive", "\(name), in every reused node")
        await reused.refill(0, post("walker", "A1"))
        await expect(reused, "xo active", "\(name), the first post is back")
        reused.close()
    }
    for handle in ["50%off", "%", "%zz", "%E0%A4%A"] {
        let page = Page()
        await page.load([post(handle, "B1", "<span dir=\"auto\">a quiet day</span>"), post("runner", "B2"), post("sitter", "B3", "<span dir=\"auto\">tea</span>")])
        await expect(page, handle == "50%off" ? "xxo active" : "oxo active", "handle \(handle)")
        page.close()
    }
    for (name, body) in textless {
        let page = Page()
        await page.load([post("walker", "C1", body), post("runner", "C2", body)])
        await expect(page, "oo inactive", name)
        page.close()
    }
    let pictures = Page()
    await pictures.load([post("walker", "D1", "<img alt=\"\">"), post("runner", "D2", "<img alt=\"\">")])
    await expect(pictures, "oo active", "posts of only a picture")
    pictures.close()
    for folder in Page.folders { try? FileManager.default.removeItem(at: folder) }
    print("posts the filter cannot read: \(right)/\(total) states right")
    exit(right == total ? 0 : 1)
}

setvbuf(stdout, nil, _IONBF, 0)
NSApplication.shared.setActivationPolicy(.accessory)
Task { await run() }
NSApplication.shared.run()
