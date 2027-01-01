// Created: 2027-01-01
// Purpose: does the post at the top of a live page stay there when the column's width changes, with and without ReadingPlace, as a signed-out visitor
// Dependencies: testing/run_core_probe.sh, network (read only); a throwaway data store, no cookies, no keychain
// Test Status: manual; the sites decide what they show, so a page without enough to scroll is only named
import AppKit
import OhMyTweetDeckCore
import WebKit

setvbuf(stdout, nil, _IONBF, 0)
let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
let mark = """
(() => { const fixed = e => { for (; e; e = e.parentElement) if (/fixed|sticky/.test(getComputedStyle(e).position)) return true; return false; };
  for (let y = 1; y < innerHeight; y += 12) { const e = document.elementFromPoint(innerWidth / 2, y);
    if (!e || e === document.body || e === document.documentElement || fixed(e)) continue;
    const r = e.getBoundingClientRect(); if (r.height > innerHeight || scrollY < 1) continue;
    const near = [...document.querySelectorAll('a[href] time')].map(t => t.closest('a')).filter(a => a.getBoundingClientRect().top <= y).pop(); window.__href = near && near.getAttribute('href'); window.__mark = e; window.__y = y; window.__part = (y - r.top) / r.height; return e.tagName + ' ' + (e.innerText || '').slice(0, 30).replace(/\\n/g, ' '); } return ''; })()
"""
let moved = """
(() => { const r = __mark.getBoundingClientRect(); return __mark.isConnected ? String(Math.round(r.top + __part * r.height - __y))  : (() => { const a = [...document.querySelectorAll('a[href] time')].map(t => t.closest('a')).find(a => a.getAttribute('href') === __href); return a ? 'drawn anew, its post starts at ' + Math.round(a.getBoundingClientRect().top) : 'gone'; })(); })()
"""
@MainActor func visit(_ address: String, keeps: Bool) async -> String {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = .all
    if keeps { config.userContentController.addUserScript(WKUserScript(source: ReadingPlace.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: ReadingPlace.worldName))) }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 375, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = WKWebView(frame: window.contentLayoutRect, configuration: config)
    view.customUserAgent = agent
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    view.load(URLRequest(url: URL(string: address)!))
    func ask(_ s: String) async -> String { (try? await view.evaluateJavaScript(s)).map { "\($0)" } ?? "no answer" }
    try? await Task.sleep(for: .seconds(8))
    for y in stride(from: 300, through: 2100, by: 300) { _ = await ask("scrollTo(0, \(y)); 0"); try? await Task.sleep(for: .seconds(0.4)) }
    try? await Task.sleep(for: .seconds(2))
    var out: [String] = []
    for width in [500, 375, 750, 375] {
        let what = await ask(mark)
        if what.isEmpty || what == "no answer" { out.append("nothing to read"); continue }
        window.setContentSize(NSSize(width: width, height: 900))
        try? await Task.sleep(for: .seconds(1.5))
        out.append("\(width): \(await ask(moved)) px")
    }
    return out.joined(separator: ", ") + " (scrollY \(await ask("Math.round(scrollY)")) at \(view.url?.path ?? "?"))"
}
NSApplication.shared.setActivationPolicy(.accessory)
Task { @MainActor in
    for address in CommandLine.arguments.dropFirst() {
        print("\(address)\n  without: \(await visit(address, keeps: false))\n  with:    \(await visit(address, keeps: true))")
    }
    exit(0)
}
NSApplication.shared.run()
