// Created: 2027-01-01
// Purpose: text typed into a column after the app decided to refresh it and before the new page arrived: is it still there, and does a column without text still get its new page
// Dependencies: testing/run_model_probe.sh; a slow server on 127.0.0.1, no live site
// Test Status: prints k/N; -v lists the failures
import AppKit
import Network
import OhMyTweetDeckCore
import WebKit

setvbuf(stdout, nil, _IONBF, 0)
let verbose = CommandLine.arguments.contains("-v")
func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
final class Count: @unchecked Sendable { private let l = NSLock(); private var n = 0; func next() -> Int { l.withLock { n += 1; return n } } }
let count = Count()
let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let listener = try! NWListener(using: parameters), ready = DispatchSemaphore(value: 0)
listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
listener.newConnectionHandler = { c in
    c.start(queue: .global())
    c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
        let isPage = String(decoding: data ?? Data(), as: UTF8.self).hasPrefix("GET /c")
        let body = isPage ? "<!doctype html><title>\(count.next())</title><textarea id=t></textarea><div id=e contenteditable></div>" : ""
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}
listener.start(queue: .global()); ready.wait()
let port = listener.port!.rawValue
let load = #selector(WKWebView.load(_:) as (WKWebView) -> (URLRequest) -> WKNavigation?)
let method = class_getInstanceMethod(WKWebView.self, load)!
let original = unsafeBitCast(method_getImplementation(method), to: (@convention(c) (WKWebView, Selector, NSURLRequest) -> WKNavigation?).self)
let local: @convention(block) (WKWebView, NSURLRequest) -> WKNavigation? = { view, request in
    original(view, load, NSURLRequest(url: URL(string: "http://127.0.0.1:\(port)\(request.url!.path)")!))
}
method_setImplementation(method, imp_implementationWithBlock(local))
@MainActor func ask(_ view: WKWebView, _ script: String) async -> String { (try? await view.evaluateJavaScript(script)).map { "\($0)" } ?? "nothing" }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
UserDefaults.standard.setVolatileDomain([AutoRefresh.defaultsKey: 0], forName: UserDefaults.argumentDomain)
Task { @MainActor in
    let pool = WebViewPool()
    let columns = (0..<12).map { Column(service: .x, feed: Feed(title: "c\($0)", path: "/c\($0)")) }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    for (n, c) in columns.enumerated() {
        let v = pool.webView(for: c)
        v.frame = NSRect(x: n * 100, y: 0, width: 100, height: 600)
        window.contentView!.addSubview(v)
    }
    window.orderBack(nil)
    var kept = 0, typed = 0, fresh = 0, idle = 0, marked = 0
    for round in 0..<5 {
        for _ in 0..<100 where !columns.allSatisfy({ pool.status.columns[$0.id]?.updated != nil && pool.status.columns[$0.id]?.isLoading == false }) { await pause(0.1) }
        var old: [String] = []
        for c in columns { old.append(await ask(pool.existing(c.id)!, "document.title")) }
        pool.reloadAll()
        await pause([0.15, 0.3, 0.5, 0.7, 0.85][round])
        for (n, c) in columns.enumerated() where n % 2 == 0 {
            _ = await ask(pool.existing(c.id)!, n % 4 == 0 ? "t.value = 'unsent'; 0" : "e.textContent = 'unsent'; 0")
        }
        await pause(4)
        for (n, c) in columns.enumerated() {
            let v = pool.existing(c.id)!, title = await ask(v, "document.title")
            if n % 2 == 0 {
                typed += 1
                let text = await ask(v, "t.value + e.textContent")
                if text == "unsent" { kept += 1 } else if verbose { print("  round \(round) c\(n): text is '\(text)'") }
                if pool.status.columns[c.id]?.keptDraft == true { marked += 1 }
            } else {
                idle += 1
                if title != old[n] { fresh += 1 } else if verbose { print("  round \(round) c\(n): not refreshed") }
            }
            pool.reload(c, home: true)
        }
        await pause(2.5)
    }
    print("  \(kept)/\(typed) unsent texts kept, \(marked)/\(typed) marked orange, \(fresh)/\(idle) other columns refreshed")
    print("late_draft_probe: \(kept + marked + fresh)/\(typed * 2 + idle)")
    exit(kept + marked + fresh == typed * 2 + idle ? 0 : 1)
}
app.run()
