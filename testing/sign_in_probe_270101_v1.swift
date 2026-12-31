// Created: 2027-01-01
// Purpose: Press "continue with another provider" on the live sign-in pages and count the hops that would leave the column.
// Dependencies: WebKit, network, the sources run_probe.sh adds; logged out, non-persistent data store
// Test Status: manual; nothing is typed or sent, so hops after the credentials are not covered
// Usage: testing/run_probe.sh testing/sign_in_probe_270101_v1.swift [part of a page address ...]
import AppKit
import WebKit

let pages: [(service: Service, address: String)] = [
    (.x, "https://x.com/"), (.x, "https://x.com/i/flow/login"), (.x, "https://x.com/i/flow/signup"),
    (.threads, "https://www.threads.com/login"), (.threads, "https://www.threads.com/"),
    (.instagram, "https://www.instagram.com/accounts/login/"), (.instagram, "https://www.instagram.com/accounts/emailsignup/"),
    (.youtube, "https://www.youtube.com/signin"), (.youtube, "https://www.youtube.com/"),
    (.threads, "https://www.facebook.com/login.php"), (.instagram, "https://www.facebook.com/login.php"),
].filter { page in CommandLine.arguments.count < 2 || CommandLine.arguments.dropFirst().contains(where: page.address.contains) }
// Buttons, links and the providers' own button frames that name a provider or signing in.
let helpers = """
const all = () => document.querySelectorAll('button, a, [role=button], [role=link], iframe');
const name = e => e.tagName === 'IFRAME' ? 'frame ' + (e.src || '').split('?')[0]
  : (e.innerText || e.getAttribute('aria-label') || '').trim().slice(0, 40);
const middle = e => {
  e.scrollIntoView({ block: 'center' });
  const r = e.getBoundingClientRect();
  return r.width < 20 || r.height < 10 ? null : [r.left + r.width / 2, r.top + r.height / 2];
};
"""
let findButtons = helpers + """
const words = /google|apple|facebook|instagram|sign in|log in|로그인|계속/i;
return [...new Set([...all()].filter(e => words.test(name(e)) && middle(e)).map(name))];
"""
let findPlace = helpers + "return [...all()].filter(e => name(e) === label).map(middle).find(p => p) || null;"

@MainActor final class Runner: NSObject, WKNavigationDelegate, WKUIDelegate {
    var web = WKWebView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    var service = Service.x, follower = LinkFollower(), recording = false
    var hops: [String] = [], left = false, isWrappedLink = false

    func open(_ address: String) async {
        web.navigationDelegate = nil
        web.stopLoading()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 900), configuration: config)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"
        web.navigationDelegate = self
        web.uiDelegate = self
        window.contentView = web
        window.orderBack(nil)
        follower = LinkFollower()
        recording = false
        hops = []
        left = false
        isWrappedLink = false
        web.load(URLRequest(url: URL(string: address)!))
        try? await Task.sleep(for: .seconds(6))
    }

    func run() async {
        var wrong = 0, total = 0, silent = 0, wrapped = 0
        for page in pages {
            service = page.service
            await open(page.address)
            let labels = (try? await web.callAsyncJavaScript(findButtons, contentWorld: .defaultClient)) as? [String] ?? []
            print("\(page.service) \(page.address) (shows \(web.url?.host ?? "-")): \(labels.count) buttons")
            for label in labels {
                await open(page.address)
                let place = try? await web.callAsyncJavaScript(findPlace, arguments: ["label": label], contentWorld: .defaultClient)
                try? await Task.sleep(for: .milliseconds(300))
                recording = true
                if let at = place as? [Double] { click(NSPoint(x: at[0], y: 900 - at[1])) }
                try? await Task.sleep(for: .seconds(5))
                recording = false
                guard !hops.isEmpty else {
                    silent += 1
                    print("  no hop  \(label)")
                    continue
                }
                if isWrappedLink {
                    wrapped += 1
                    print("  wrapped \(label): \(hops.joined(separator: " -> "))")
                    continue
                }
                total += 1
                if left { wrong += 1 }
                print("  \(left ? "LEFT  " : "column")  \(label): \(hops.joined(separator: " -> "))")
            }
        }
        print("sign-in: \(wrong) of \(total) sign-in controls left the column (\(wrapped) wrapped outside links and \(silent) controls that opened no page not counted)")
        exit(wrong == 0 ? 0 : 1)
    }

    func click(_ point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            type == .leftMouseDown ? web.mouseDown(with: event) : web.mouseUp(with: event)
        }
    }

    func note(_ url: URL, _ destination: LinkPolicy.Destination?, _ kind: String) {
        guard recording else { return }
        if hops.isEmpty { isWrappedLink = kind == "link" && LinkPolicy.isRedirector(url) }
        hops.append("\(kind) \(url.host ?? url.absoluteString)\(url.path.prefix(30))" + (LinkPolicy.isRedirector(url) ? " [\(url.absoluteString.prefix(160))]" : ""))
        switch destination {
        case .browser, .ignore:
            left = true
            hops.append("(not in the column)")
        case .column, nil: break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard a.targetFrame?.isMainFrame == true, let url = a.request.url else { return decisionHandler(.allow) }
        let isClick = a.navigationType == .linkActivated
        let destination = follower.reroute(url, from: service, isClick: isClick, page: webView.url)
        note(url, destination, isClick ? "link" : "script")
        guard let destination else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if case .column(let to) = destination { load(to) }
    }

    func webView(_ webView: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                 for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = a.request.url else { return nil }
        let destination = LinkPolicy.destination(for: url, from: service)
        note(url, destination, "popup")
        if case .column(let to) = destination { load(to) }
        return nil
    }

    func load(_ url: URL) {
        follower.willLoadLink()
        web.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didCommit n: WKNavigation!) { follower.settled(on: webView.url) }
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
