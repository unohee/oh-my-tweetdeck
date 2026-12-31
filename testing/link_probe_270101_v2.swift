// Created: 2027-01-01
// Purpose: Click real redirecting links in a WKWebView and count the external pages that load inside the column.
// Dependencies: WebKit, network, Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift; logged out, non-persistent data store
// Test Status: manual; exits 0 when every link ends where it should
// Usage: testing/run_probe.sh testing/link_probe_270101_v2.swift
// Same routing code as WebViewPool, but records instead of opening the browser.
import AppKit
import WebKit

let external = "https%3A%2F%2Fexample.com%2Fomt"
let cases: [(service: Service, link: String, leaves: Bool)] = [
    (.youtube, "https://www.youtube.com/about/", true), (.x, "https://careers.x.com/", true),
    (.youtube, "https://about.google.com/", true),
    (.youtube, "https://www.google.com/amp/s/example.com/", true),
    (.youtube, "https://music.youtube.com/redirect?q=\(external)", true),
    (.threads, "https://www.threads.com/linkshim/?u=\(external)", true),
    (.threads, "https://www.facebook.com/l.php?u=\(external)", true),
    (.threads, "https://l.threads.com/?u=\(external)", true),
    (.youtube, "https://youtu.be/dQw4w9WgXcQ", false), (.youtube, "https://www.youtube.com/jobs", false),
    (.youtube, "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F", false),
    (.x, "https://x.com/login", false), (.x, "https://x.com/i/flow/login", false),
    (.threads, "https://www.threads.com/login", false), (.instagram, "https://www.instagram.com/accounts/login/", false),
    (.youtube, "https://www.youtube.com/signin", false), (.x, "https://appleid.apple.com/", false),
    (.x, "https://twitter.com/github", false), (.threads, "https://www.threads.net/@github", false),
]

@MainActor final class Runner: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    var service = Service.x, follower = LinkFollower(), clicked = false
    var opened: URL?
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
        super.init()
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
        web.navigationDelegate = self
        web.uiDelegate = self
    }
    func run() async {
        var wrong = 0, total = 0
        for c in cases { for target in ["_self", "_blank"] {
            service = c.service; clicked = false; follower = LinkFollower(); opened = nil
            web.loadHTMLString("<a id=a target=\(target) href=\"\(c.link.replacingOccurrences(of: "&", with: "&amp;"))\">x</a>", baseURL: service.origin)
            try? await Task.sleep(for: .seconds(1))
            clicked = true
            _ = try? await web.evaluateJavaScript("document.getElementById('a').click(); 0")
            for _ in 0..<50 where opened == nil { try? await Task.sleep(for: .milliseconds(100)) }
            total += 1
            if c.link.contains("login") || c.link.contains("ignin") || c.link.contains("Login") {
                let fields = try? await web.evaluateJavaScript("document.querySelectorAll('input:not([type=hidden])').length")
                print("  sign-in \(target) \(c.link): \(web.url?.host ?? "-"), \(fields ?? "?") visible inputs")
            }
            if (opened != nil) != c.leaves {
                wrong += 1
                print("  \(target) \(c.link): browser \(opened?.absoluteString ?? "-"), column \(web.url?.absoluteString.prefix(120) ?? "-")")
            }
        } }
        print("redirects: \(wrong) of \(total) clicks ended in the wrong place")
        exit(wrong == 0 ? 0 : 1)
    }
    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard clicked, a.targetFrame?.isMainFrame == true, let url = a.request.url else { return decisionHandler(.allow) }
        let isClick = a.navigationType == .linkActivated
        guard let destination = follower.reroute(url, from: service, isClick: isClick, page: webView.url)
        else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        open(destination)
    }
    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                 for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = a.request.url { open(LinkPolicy.destination(for: url, from: service)) }
        return nil
    }
    func webView(_ webView: WKWebView, didCommit n: WKNavigation!) { follower.settled(on: webView.url) }
    func open(_ destination: LinkPolicy.Destination) {
        switch destination {
        case .column(let url): follower.willLoadLink(); web.load(URLRequest(url: url))
        case .browser(let url): opened = url
        case .ignore: break
        }
    }
}
setvbuf(stdout, nil, _IONBF, 0)
var keep: [AnyObject] = []  // delegates are weak
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let runner = Runner()
    let window = NSWindow(contentRect: runner.web.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = runner.web
    window.orderBack(nil)
    keep = [runner, window]
    Task { await runner.run() }
}
app.run()
