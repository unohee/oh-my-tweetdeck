// Created: 2027-01-01
// Purpose: Count pages reached by a link that redirect to another site and open there exactly once, and sign-in pages that must stay in the column.
// Dependencies: WebKit, the sources run_probe.sh adds; simulated pages, non-persistent data store
// Test Status: manual; the pages are simulated, no live site was seen doing this
// Usage: testing/run_probe.sh testing/client_redirect_probe_270101_v1.swift
import AppKit
import WebKit

let target = "https://example.com/omt"
let button = "<body style='margin:0'><button style='width:480px;height:900px' onclick=\"location.href='\(target)'\">sign in</button>"
let pages: [(name: String, html: String)] = [
    ("button, clicked", button), ("sign-in host button, clicked", button), ("page not reached by a link", "<script>location.href='\(target)'</script>"),
    ("inline script", "<script>location.href='\(target)'</script>"),
    ("inline replace", "<script>location.replace('\(target)')</script>"),
    ("onload script", "<body onload=\"location.href='\(target)'\">x</body>"),
    ("meta refresh 0", "<meta http-equiv=refresh content='0;url=\(target)'>x"),
    ("meta refresh 1", "<meta http-equiv=refresh content='1;url=\(target)'>x"),
    ("script after 1 s", "<script>setTimeout(()=>{location.href='\(target)'},1000)</script>x"),
    ("script and meta refresh", "<meta http-equiv=refresh content='1;url=\(target)'><script>location.href='\(target)'</script>x"),
    ("meta refresh 5", "<meta http-equiv=refresh content='5;url=\(target)'>x"),
    ("meta refresh 15", "<meta http-equiv=refresh content='15;url=\(target)'>x"),
    ("script after 5 s", "<script>setTimeout(()=>{location.href='\(target)'},5000)</script>x"),
    ("script after 5 s, clicked elsewhere first", "<script>setTimeout(()=>{location.href='\(target)'},5000)</script>x"),
    ("form submit", "<form id=f action='\(target)'></form><script>f.submit()</script>"),
]

@MainActor final class Runner: NSObject, WKNavigationDelegate {
    var web = WKWebView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    let service: Service
    var follower = LinkFollower(), opened = 0
    var right = 0, total = 0, back = 0, away = 0
    init(_ service: Service) { self.service = service }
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
        for page in pages {
            opened = 0; follower = LinkFollower()
            newColumn()
            web.loadSimulatedRequest(URLRequest(url: service.origin.appending(path: "feed")), responseHTML: "feed")
            try? await Task.sleep(for: .seconds(0.5))
            if !page.name.contains("not reached") { follower.willLoadLink() }
            let signIn = page.name.contains("sign-in")
            let address = signIn ? URL(string: "https://accounts.google.com/leaving")! : service.origin.appending(path: "leaving")
            web.loadSimulatedRequest(URLRequest(url: address), responseHTML: page.html)
            if page.name.contains("clicked elsewhere") { try? await Task.sleep(for: .seconds(1)); click() }
            let isButton = page.html == button
            defer { if !signIn { away += 1; if web.url?.path == "/feed" { back += 1 } } }
            try? await Task.sleep(for: .seconds(page.name.hasSuffix("15") ? 20 : page.name.contains("5") ? 8 : 2.5))
            if isButton { click(); try? await Task.sleep(for: .seconds(2.5)) }
            total += 1
            if opened == (signIn ? 0 : 1), (web.url?.host == "example.com") == signIn { right += 1 } else { print("  \(service) \(page.name): opened \(opened) times, column \(web.url?.absoluteString ?? "-")") }
        }
    }
    func click() {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 240, y: 450), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            type == .leftMouseDown ? web.mouseDown(with: event) : web.mouseUp(with: event)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url, let destination = follower.reroute(
            url, from: service, isClick: a.navigationType == .linkActivated, page: webView.url
        ) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if case .browser = destination { opened += 1 }
    }
    func webView(_ webView: WKWebView, didCommit n: WKNavigation!) { follower.settled(on: webView.url) }
}
setvbuf(stdout, nil, _IONBF, 0)
var keep: [Runner] = []  // delegates are weak
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    keep = Service.allCases.map(Runner.init)
    let runs = keep.map { runner in Task { await runner.run() } }
    Task {
        for run in runs { await run.value }
        let sum = { (value: KeyPath<Runner, Int>) in keep.map { $0[keyPath: value] }.reduce(0, +) }
        print("client redirects: \(sum(\.right))/\(sum(\.total)) ended in the right place, \(sum(\.back))/\(sum(\.away)) brought the column back to its feed")
        exit(sum(\.right) == sum(\.total) ? 0 : 1)
    }
}
app.run()
