// Created: 2027-01-01
// Purpose: What a recovered column keeps: the opened post, scroll position, unsent text, its wiring, and no stuck web process left behind.
// Dependencies: Network, WebKit, the sources run_app_probe.sh adds; pages come from 127.0.0.1, no cookies, no keychain, the deck's timer runs ten times faster
// Test Status: manual, about 75 s; only this process's own web processes are killed
// Usage: testing/run_app_probe.sh testing/column_recovery_probe_270101_v1.swift
import AppKit
import Network
import ObjectiveC
import OhMyTweetDeckCore
import SwiftUI
import WebKit

let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

let openPost = "history.pushState(null,'','/post');document.title='post';"
let pages = [
    "/crashed": "<title>feed</title><script>if(!sessionStorage.n){sessionStorage.n=1;setTimeout(()=>{\(openPost)},500)}</script>",
    // The post hangs before anything of it is shown, so its column is replaced again and again.
    "/stuck": "<title>feed</title><script>setTimeout(()=>{history.pushState(null,'','/stuck-post');for(;;){}},500)</script>",
    "/stuck-post": "<title>post</title><script>for(;;){}</script>",
    "/scrolled": "<title>feed</title><div style=height:4000px>feed</div><img src=/never><script>setTimeout(()=>scrollTo(0,900),300)</script>",
    "/draft": "<title>feed</title><img src=/never><textarea>unsent</textarea>",
    "/healthy": "<title>feed</title>",
]
let queue = DispatchQueue(label: "server")
var connections: [NWConnection] = []
let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let listener = try! NWListener(using: parameters)
listener.newConnectionHandler = { c in
    connections.append(c)
    c.start(queue: queue)
    c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
        let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        if path == "/never" {
            return c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 999\r\n\r\nx".utf8), completion: .idempotent)
        }
        let body = pages[path] ?? "<title>post</title>"
        c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8),
               contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
listener.start(queue: queue)
while listener.port == nil || listener.port == .any { usleep(10_000) }
let port = Int(listener.port!.rawValue)

func redirectLoads() {
    let selector = #selector(WKWebView.load(_:) as (WKWebView) -> (URLRequest) -> WKNavigation?)
    let method = class_getInstanceMethod(WKWebView.self, selector)!
    typealias Load = @convention(c) (WKWebView, Selector, NSURLRequest) -> WKNavigation?
    let original = unsafeBitCast(method_getImplementation(method), to: Load.self)
    let block: @convention(block) (WKWebView, NSURLRequest) -> WKNavigation? = { view, request in
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.scheme = "http"; parts.host = "127.0.0.1"; parts.port = port
        return original(view, selector, NSURLRequest(url: parts.url!))
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
}
func quickenTimers() {
    let selector = NSSelectorFromString("scheduledTimerWithTimeInterval:repeats:block:")
    let method = class_getClassMethod(Timer.self, selector)!
    typealias Make = @convention(c) (AnyClass, Selector, Double, Bool, @escaping @convention(block) (Timer) -> Void) -> Timer
    let original = unsafeBitCast(method_getImplementation(method), to: Make.self)
    let block: @convention(block) (AnyClass, Double, Bool, @escaping @convention(block) (Timer) -> Void) -> Timer = {
        original($0, selector, $1 >= 10 ? $1 / 10 : $1, $2, $3)
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
}
@MainActor func webProcess(_ view: WKWebView?) -> pid_t { (view?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 }

setvbuf(stdout, nil, _IONBF, 0)
UserDefaults.standard.register(defaults: [AutoRefresh.defaultsKey: 0])
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
var keep: [Any] = []
MainActor.assumeIsolated {
    redirectLoads()
    quickenTimers()
    let pool = WebViewPool()
    let filter = FeedFilterController(store: FilterRuleStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("omt-\(UUID()).json")))
    pool.feedFilter = filter
    let columns = pages.keys.filter { $0 != "/stuck-post" }.sorted().map { Column(service: $0 == "/stuck" ? .threads : .x, feed: Feed(title: $0, path: $0)) }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    // Code before app.run() has no pool that is ever drained, and the first views would never go.
    autoreleasepool {
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) { ForEach(columns) { WebColumnView(column: $0, pool: pool).frame(width: 300) } })
        window.orderBack(nil)
    }
    keep = [pool, filter, window]
    @MainActor func view(_ path: String) -> WKWebView? { pool.existing(columns.first { $0.feed.path == path }!.id) }
    var seconds = 0, bad = 0, total = 0
    // Pids only: a kept reference to a replaced view would keep its process alive.
    var stuck: [pid_t] = [], healthy: ObjectIdentifier?, scripts = 0
    @MainActor func check(_ what: String, _ isRight: Bool, _ seen: Any) {
        total += 1
        if !isRight { bad += 1 }
        print("  \(isRight ? "ok   " : "WRONG") \(what): \(seen)")
    }
    // A timer, not a Task: values in an async frame stay alive across its waits.
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { autoreleasepool {
        seconds += 1
        let pid = webProcess(view("/stuck"))
        if pid > 0, !stuck.contains(pid) { stuck.append(pid) }
        if seconds == 3 {
            healthy = view("/healthy").map(ObjectIdentifier.init)
            scripts = view("/stuck")?.configuration.userContentController.userScripts.count ?? 0
        }
        if seconds == 4 { kill(webProcess(view("/crashed")), SIGKILL) }
        guard seconds == 70 else { return }
        let alive = stuck.filter { kill($0, 0) == 0 }
        check("a page that hangs at every load was replaced", stuck.count >= 4, "\(stuck.count - 1) times")
        check("stuck web processes left", alive.count <= 1, "\(alive.count) of \(stuck.count) alive")
        let new = view("/stuck")
        check("the new view is wired like the old one",
              new?.uiDelegate === pool && new?.navigationDelegate === pool && new?.customUserAgent == deckUserAgent
                && scripts == 2 && new?.configuration.userContentController.userScripts.count == scripts, "\(scripts) scripts")
        check("the new view fills the column", new?.window === window && new?.frame.size == NSSize(width: 300, height: 700), new?.frame.size ?? .zero)
        check("a healthy column kept its view", view("/healthy").map(ObjectIdentifier.init) == healthy, healthy != nil)
        check("the way back from a recovered post", view("/crashed")?.canGoBack == true, view("/crashed")?.url?.path ?? "-")
        view("/crashed")?.evaluateJavaScript("document.title") { value, _ in MainActor.assumeIsolated { check("the crashed column shows its post", value as? String == "post", value ?? "-") } }
        view("/scrolled")?.evaluateJavaScript("scrollY") { value, _ in MainActor.assumeIsolated { check("scroll position beside a load that never ends", value as? Double == 900, value ?? "-") } }
        view("/draft")?.evaluateJavaScript("document.querySelector('textarea').value") { value, _ in MainActor.assumeIsolated { check("unsent text beside a load that never ends", value as? String == "unsent", value ?? "-") } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for pid in stuck { kill(pid, SIGKILL) }
            print("column recovery: \(bad) of \(total) wrong")
            exit(bad == 0 && total == 9 ? 0 : 1)
        }
    } } }
}
app.run()
