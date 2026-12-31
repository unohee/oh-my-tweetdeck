// Created: 2027-01-01
// Purpose: Run AutoRefresh.probeScript on live idle pages (nothing typed) and list every editor that holds text.
// Dependencies: WebKit, network, Sources/OhMyTweetDeckCore/AutoRefresh.swift; logged out, non-persistent data store
// Test Status: manual
// Usage: build like draft_probe_270101_v3.swift, then run with page URLs as arguments
import AppKit
import WebKit

let pages = CommandLine.arguments.dropFirst().compactMap { URL(string: $0) }
let listing = """
JSON.stringify(Array.from(document.querySelectorAll('textarea, [contenteditable]'), e => ({
  tag: e.tagName, name: e.name || e.id || e.getAttribute('aria-label') || '', hidden: e.getClientRects().length === 0,
  readOnly: !!e.readOnly, disabled: !!e.disabled, length: ((e.value !== undefined ? e.value : e.innerText) || '').trim().length })))
"""
@MainActor final class Runner {
    var webs: [WKWebView] = []
    func run() async {
        for page in pages {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
            web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
            web.load(URLRequest(url: page))
            webs.append(web)
        }
        try? await Task.sleep(for: .seconds(15))
        for web in webs {
            let state = try? await web.evaluateJavaScript(AutoRefresh.probeScript) as? String
            let editors = try? await web.evaluateJavaScript(listing) as? String
            print(web.url?.absoluteString ?? "-", "\n  ", state ?? "no probe", "\n  ", editors ?? "-")
        }
        exit(0)
    }
}
setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let runner = MainActor.assumeIsolated { Runner() }
Task { @MainActor in await runner.run() }
app.run()
