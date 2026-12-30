// Created: 2026-12-03
// Purpose: run AdBlockScript against fixture DOMs (x / threads / instagram) in a real WKWebView.
// Dependencies: macOS WebKit; reads Sources/OhMyTweetDeck/AdBlockScript.swift
// Test Status: fixtures only, no network, no live account.
import AppKit
import WebKit

let src = try! String(contentsOfFile: "Sources/OhMyTweetDeck/AdBlockScript.swift", encoding: .utf8)
let a = src.range(of: "#\"\"\"\n")!.upperBound
let b = src.range(of: "\n\"\"\"#", range: a..<src.endIndex)!.lowerBound
let labels = #"["ad","promoted","sponsored","광고","스폰서"]"#
func script(_ on: Bool) -> String {
    String(src[a..<b]).replacingOccurrences(of: "__LABELS__", with: labels)
        .replacingOccurrences(of: "__ENABLED__", with: on ? "true" : "false")
}

struct Case { let name: String; let base: String; let html: String; let hidden: [String] }
let cases = [
    Case(name: "x", base: "https://x.com", html: """
    <div data-testid="cellInnerDiv" id="a"><article data-testid="tweet"><div><span>Ad</span></div><div data-testid="tweetText"><span>hello</span></div></article></div>
    <div data-testid="cellInnerDiv" id="b"><article data-testid="tweet"><div data-testid="tweetText"><span>Ad</span></div></article></div>
    <div data-testid="cellInnerDiv" id="c"><article data-testid="tweet"><span>Promoted</span><a href="/x"><span>Ad</span></a></article></div>
    <div data-testid="cellInnerDiv" id="e"><article data-testid="tweet"><div data-testid="tweetText"><span>hi</span></div><div><span>lightsprint.ai에서 온 광고</span></div></article></div>
    <div data-testid="cellInnerDiv" id="f"><article data-testid="tweet"><div data-testid="tweetText"><span>이건 에서 온 광고</span></div></article></div>
    <div data-testid="cellInnerDiv" id="g"><div data-testid="placementTracking"><article data-testid="tweet"><div data-testid="tweetText"><span>buy</span></div></article></div></div>
    <div data-testid="cellInnerDiv" id="h"><article data-testid="tweet"><div data-testid="card.spineClickTarget"><a href="https://ad.example/?utm=1"><div><span>anatobase.com에서 온 광고</span></div></a></div></article></div>
    <div data-testid="cellInnerDiv" id="i"><article data-testid="tweet"><div data-testid="tweetText"><span>hi</span></div><div><div data-testid="placementTracking"><span>organic video</span></div></div></article></div>
    <div data-testid="cellInnerDiv" id="d"><article data-testid="tweet"><span>평범한 글 광고 아님</span></article></div>
    """, hidden: ["a", "c", "e", "g", "h"]),
    Case(name: "threads", base: "https://www.threads.com", html: """
    <div data-pressable-container="true" id="a"><span dir="auto">user</span><span dir="auto">Sponsored</span><span dir="auto">buy</span></div>
    <div data-pressable-container="true" id="b"><span dir="auto">user</span><span dir="auto">sponsored by me</span></div>
    <div data-pressable-container="true" id="c"><span dir="auto">user</span><span dir="auto">광고</span></div>
    """, hidden: ["a", "c"]),
    Case(name: "instagram", base: "https://www.instagram.com", html: """
    <article id="a"><header><span>acct</span><span>스폰서</span></header></article>
    <article id="b"><header><span>acct</span></header><div>nice</div></article>
    """, hidden: ["a"]),
]

final class Runner: NSObject, WKNavigationDelegate {
    var idx = 0, failed = false
    var web: WKWebView!
    var window: NSWindow!
    func next() {
        guard idx < cases.count else { print(failed ? "FAIL" : "ALL PASS"); exit(failed ? 1 : 0) }
        let c = cases[idx]
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: script(true), injectionTime: .atDocumentStart,
                                                             forMainFrameOnly: true, in: .page))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 600), configuration: cfg)
        web.navigationDelegate = self
        // requestAnimationFrame only runs for a view that is in a window.
        window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        web.loadHTMLString("<html><body>\(c.html)</body></html>", baseURL: URL(string: c.base))
    }
    func webView(_ w: WKWebView, didFinish _: WKNavigation!) {
        let c = cases[idx]
        let js = "return new Promise(r => setTimeout(() => r(JSON.stringify([...document.querySelectorAll('[data-omt-ad], [id]')].filter(e => e.hasAttribute('data-omt-ad') || getComputedStyle(e).display === 'none').map(e => e.id).filter(Boolean).sort())), 300))"
        w.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
            if case .success(let v) = r {
                let got = (try? JSONDecoder().decode([String].self, from: Data((v as! String).utf8))) ?? []
                let ok = got == c.hidden
                if !ok { self.failed = true }
                print("\(c.name): hidden=\(got) expected=\(c.hidden) \(ok ? "ok" : "MISMATCH")")
                // Switching off must reveal everything again.
                w.callAsyncJavaScript("window.__omtAds.setEnabled(false); return document.querySelectorAll('[data-omt-ad]').length",
                                      arguments: [:], in: nil, in: .page) { r2 in
                    if case .success(let n) = r2 { let z = (n as? Int) == 0; if !z { self.failed = true }; print("  off -> marked=\(n) \(z ? "ok" : "MISMATCH")") }
                    else { self.failed = true; print("  off failed \(r2)") }
                    self.idx += 1; self.next()
                }
            } else { self.failed = true; print("js error \(r)"); self.idx += 1; self.next() }
        }
    }
}
let app = NSApplication.shared
let runner = Runner()
DispatchQueue.main.async { runner.next() }
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("TIMEOUT"); exit(2) }
app.run()
