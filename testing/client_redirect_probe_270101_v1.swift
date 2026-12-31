// Created: 2027-01-01
// Purpose: Count link targets on a deck site that leave by script after their page is shown, and still stay in the column.
// Dependencies: WebKit, Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift; simulated pages, non-persistent data store
// Test Status: manual; the pages are simulated, no live site was seen doing this
// Usage: d=$(mktemp -d) && cp testing/client_redirect_probe_270101_v1.swift $d/main.swift && swiftc $d/main.swift Sources/OhMyTweetDeckCore/{LinkPolicy,Service}.swift -o $d/p && $d/p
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
    ("form submit", "<form id=f action='\(target)'></form><script>f.submit()</script>"),
]

@MainActor final class Runner: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var service = Service.x, follower = LinkFollower(), opened = false
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
        super.init()
        web.navigationDelegate = self
    }
    func run() async {
        var right = 0, total = 0
        for page in pages { for next in Service.allCases {
            service = next; opened = false; follower = LinkFollower()
            follower.willLoadLink()
            web.loadSimulatedRequest(URLRequest(url: service.origin.appending(path: "leaving")), responseHTML: page.html)
            for _ in 0..<30 where !opened { try? await Task.sleep(for: .milliseconds(100)) }
            total += 1
            if opened { right += 1 } else { print("  \(next) \(page.name): column \(web.url?.absoluteString ?? "-")") }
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
        if case .browser = destination { opened = true }
    }
    func webView(_ webView: WKWebView, didCommit n: WKNavigation!) { follower.loadSettled() }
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
