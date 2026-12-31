// Created: 2027-01-01
// Purpose: Count pages reached by a link that redirect to another site after they are shown, and open there exactly once.
// Dependencies: WebKit, Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift; simulated pages, non-persistent data store
// Test Status: manual; the pages are simulated, no live site was seen doing this
// Usage: testing/run_probe.sh testing/client_redirect_probe_270101_v1.swift
import AppKit
import WebKit

let target = "https://example.com/omt"
let pages: [(name: String, html: String)] = [
    ("inline script", "<script>location.href='\(target)'</script>"),
    ("inline replace", "<script>location.replace('\(target)')</script>"),
    ("onload script", "<body onload=\"location.href='\(target)'\">x</body>"),
    ("meta refresh 0", "<meta http-equiv=refresh content='0;url=\(target)'>x"),
    ("meta refresh 1", "<meta http-equiv=refresh content='1;url=\(target)'>x"),
    ("script after 1 s", "<script>setTimeout(()=>{location.href='\(target)'},1000)</script>x"),
    ("script and meta refresh", "<meta http-equiv=refresh content='1;url=\(target)'><script>location.href='\(target)'</script>x"),
    ("meta refresh 5", "<meta http-equiv=refresh content='5;url=\(target)'>x"),
    ("form submit", "<form id=f action='\(target)'></form><script>f.submit()</script>"),
]

@MainActor final class Runner: NSObject, WKNavigationDelegate {
    var web = WKWebView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    var service = Service.x, follower = LinkFollower(), opened = 0
    func newColumn() {
        web.navigationDelegate = nil
        web.stopLoading()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
        web.navigationDelegate = self
        window.contentView = web
        window.orderBack(nil)
    }
    func run() async {
        var right = 0, total = 0
        for page in pages { for next in Service.allCases {
            service = next; opened = 0; follower = LinkFollower()
            newColumn()
            follower.willLoadLink()
            web.loadSimulatedRequest(URLRequest(url: service.origin.appending(path: "leaving")), responseHTML: page.html)
            try? await Task.sleep(for: .seconds(page.name.hasSuffix("5") ? 8 : 2.5))
            total += 1
            if opened == 1 { right += 1 } else { print("  \(next) \(page.name): opened \(opened) times, column \(web.url?.absoluteString ?? "-")") }
        } }
        print("client redirects: \(right)/\(total) opened in the browser")
        exit(right == total ? 0 : 1)
    }
    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url, let destination = follower.reroute(
            url, from: service, isClick: a.navigationType == .linkActivated, page: webView.url
        ) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if case .browser = destination { opened += 1 }
    }
    func webView(_ webView: WKWebView, didCommit n: WKNavigation!) { follower.pageShown() }
}
setvbuf(stdout, nil, _IONBF, 0)
var keep: Runner?  // delegates are weak
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let runner = Runner()
    keep = runner
    Task { await runner.run() }
}
app.run()
