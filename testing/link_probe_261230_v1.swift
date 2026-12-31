// Created: 2026-12-30
// Purpose: Click external links on public pages and log which WKWebView delegate call each one reaches.
// Dependencies: WebKit, network; logged out, non-persistent data store (no live account)
// Test Status: manual. Build with LinkPolicy.swift and Service.swift (copied as main.swift).
// Usage: link_probe <x|threads|instagram|youtube> <page-url> [css selector of the link to click]
// Mirrors WebViewPool's delegate rules but prints "BROWSER <url>" instead of opening it.
import AppKit
import WebKit

let service = Service(rawValue: CommandLine.arguments[1])!
let page = URL(string: CommandLine.arguments[2])!
let selector = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : ""
let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"

@MainActor final class Runner: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    var clicked = false
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
        super.init()
        web.customUserAgent = userAgent
        web.navigationDelegate = self
        web.uiDelegate = self
        web.load(URLRequest(url: page))
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { self.click() }
    }
    func click() {
        // Prefer links whose href leaves the site or goes through a redirect shim.
        let js = """
        (() => {
          const all = Array.from(document.querySelectorAll('a[href]'));
          const site = location.hostname.split('.').slice(-2).join('.');
          const shim = a => /^https?:\\/\\/(l|lm)\\./.test(a.href) || /\\/redirect\\?/.test(a.href) || /\\/\\/t\\.co\\//.test(a.href);
          const out = a => { try { return !new URL(a.href).hostname.endsWith(site); } catch { return false; } };
          const sel = \(selector.isEmpty ? "null" : "'\(selector)'");
          const list = sel ? Array.from(document.querySelectorAll(sel)) : all.filter(shim).concat(all.filter(out));
          const report = { at: location.href, title: document.title, links: all.length, candidates: list.slice(0, 6).map(a => [a.target, a.href.slice(0, 160)]) };
          if (list[0]) setTimeout(() => list[0].click(), 50);
          return JSON.stringify(report, null, 1);
        })()
        """
        web.evaluateJavaScript(js) { r, e in
            print("PAGE", r as? String ?? "error \(String(describing: e))")
            self.clicked = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            print("END  column is at", self.web.url?.absoluteString.prefix(160) ?? "-")
            exit(0)
        }
    }
    func log(_ name: String, _ a: WKNavigationAction) {
        guard clicked else { return }
        let frame = a.targetFrame.map { $0.isMainFrame ? "main" : "sub" } ?? "nil"
        if frame == "sub" { return }
        print(name, "type=\(a.navigationType.rawValue) target=\(frame)", a.request.url?.absoluteString.prefix(200) ?? "-")
    }
    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        log("DECIDE", a)
        guard clicked, a.targetFrame?.isMainFrame == true, let url = a.request.url,
              a.navigationType == .linkActivated || LinkPolicy.isRedirector(url),
              LinkPolicy.destination(for: url, from: service) != .column(url) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        open(url)
    }
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                 for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        log("CREATE", a)
        if let url = a.request.url { open(url) }
        return nil
    }
    func open(_ url: URL) {
        switch LinkPolicy.destination(for: url, from: service) {
        case .column(let u): print("COLUMN", u); web.load(URLRequest(url: u))
        case .browser(let u): print("BROWSER", u)
        case .ignore: print("IGNORE", url)
        }
    }
    func webView(_ webView: WKWebView, didFail n: WKNavigation!, withError e: Error) { print("FAIL", (e as NSError).domain, (e as NSError).code) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { print("FAILP", (e as NSError).domain, (e as NSError).code) }
}
setvbuf(stdout, nil, _IONBF, 0)
var keep: [AnyObject] = []  // delegates are weak: hold the runner and window
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let runner = Runner()
    let window = NSWindow(contentRect: runner.web.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = runner.web
    window.orderBack(nil)
    keep = [runner, window]
}
app.run()
