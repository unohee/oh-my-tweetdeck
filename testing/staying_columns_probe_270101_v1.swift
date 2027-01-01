// Created: 2027-01-01
// Purpose: remove, add or move a column of the app's own DeckView and read what the columns that stay lose: page, web view, top post, unsent text, caret, keyboard focus
// Dependencies: testing/run_model_probe.sh; pages come from 127.0.0.1, no live site
// Test Status: prints k/N; -v lists the failures
import AppKit
import Network
import OhMyTweetDeckCore
import SwiftUI
import WebKit

setvbuf(stdout, nil, _IONBF, 0)
struct G: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
var rng = G(s: 33)
let verbose = CommandLine.arguments.contains("-v")
func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

/// Posts of uneven length, so a new column width changes how high each of them is, in five layouts that feeds use.
let layouts = ["plain", "sticky header", "inner scroller", "virtual list", "drawn anew when wide"]
func page(_ seed: UInt64) -> String {
    var g = G(s: seed)
    let texts = (0..<80).map { n in "\(n) " + String(repeating: "lorem ipsum dolor ", count: Int.random(in: 1...40, using: &g)) }
    let posts = texts.enumerated().map { "<article id=p\($0)><p>\($1)</p></article>" }.joined()
    let head = "<!doctype html><meta charset=utf-8><style>body{margin:0}article{padding:12px;border-bottom:1px solid;font:15px sans-serif}#t{position:fixed;bottom:0;left:0;width:90%}</style><textarea id=t></textarea>"
    switch Int(seed) % 5 {
    case 1: return head + "<header style='position:sticky;top:0;height:53px;background:#ddd'>Home</header>" + posts
    case 2: return head + "<style>html,body{height:100%;overflow:hidden}main{height:100%;overflow-y:auto}</style><main>\(posts)</main>"
    // Like x.com: only the posts near the screen exist, each put in place from heights measured after they were drawn.
    case 3: return head + """
        <div id=list style='position:relative'></div><script>
        const texts = \(String(decoding: try! JSONEncoder().encode(texts), as: UTF8.self)), sizes = texts.map(() => 200), cells = new Map();
        const draw = () => {
          let y = 0; const keep = new Set();
          texts.forEach((text, n) => {
            if (y + sizes[n] > scrollY - 800 && y < scrollY + innerHeight + 800) {
              keep.add(n);
              if (!cells.has(n)) { const a = document.createElement('article'); a.id = 'p' + n; a.innerHTML = '<p>' + text + '</p>'; a.style.cssText = 'position:absolute;left:0;right:0'; list.append(a); cells.set(n, a); measure.observe(a); }
              cells.get(n).style.transform = `translateY(${y}px)`;
            }
            y += sizes[n];
          });
          for (const [n, a] of cells) if (!keep.has(n)) { measure.unobserve(a); a.remove(); cells.delete(n); }
          list.style.height = y + 'px';
        };
        const measure = new ResizeObserver(() => { for (const [n, a] of cells) sizes[n] = a.offsetHeight; requestAnimationFrame(draw); });
        addEventListener('scroll', draw); draw();
        </script>
        """
    // Like threads.com: another tree with a scroller of its own on the other side of a breakpoint.
    case 4:
        let linked = texts.enumerated().map { "<article id=p\($0)><a href='/@a/post/\($0)'><time>1h</time></a><p>\($1)</p></article>" }.joined()
        return head + """
        <style>.wide{height:100vh;overflow-y:auto}</style><div id=root></div><script>
        const html = \(String(decoding: try! JSONEncoder().encode(linked), as: UTF8.self)); let wide = null;
        const draw = () => { if (wide === innerWidth > 420) return; wide = innerWidth > 420; root.innerHTML = '<div class=' + (wide ? 'wide' : 'narrow') + '>' + html + '</div>'; };
        addEventListener('resize', () => setTimeout(draw, 30)); draw();
        </script>
        """
    default: return head + posts
    }
}
final class Loads: @unchecked Sendable {
    private let lock = NSLock(); private var n: [String: Int] = [:]
    func add(_ p: String) { lock.withLock { n[p, default: 0] += 1 } }
    func of(_ p: String) -> Int { lock.withLock { n[p] ?? 0 } }
}
let loads = Loads()
let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let listener = try! NWListener(using: parameters), ready = DispatchSemaphore(value: 0)
listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
listener.newConnectionHandler = { c in
    c.start(queue: .global())
    c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
        let target = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        if target.hasPrefix("/c") { loads.add(target) }
        let body = target.hasPrefix("/c") ? page(UInt64(target.dropFirst(2)) ?? 0) : ""
        c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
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
/// The post at the top of the column and how far into it the reader is, as a part of its height.
let topPost = """
(() => { for (const a of [...document.querySelectorAll('article')].sort((a, b) => a.id.slice(1) - b.id.slice(1))) { const r = a.getBoundingClientRect(), head = document.querySelector('header') ? 53 : 0;
  if (r.bottom > head + 1) return a.id + ' ' + ((head - r.top) / r.height).toFixed(2); } return 'none' })()
"""
struct Seen {
    /// A post's bottom edge is the next one's top edge.
    var place: Double { (Double(post.dropFirst()) ?? -1) + part }
    var post: String, part: Double, text: String, caret: String, focus: Bool, view: ObjectIdentifier, loads: Int
}

@MainActor func look(_ column: Column, _ model: AppModel, _ window: NSWindow) async -> Seen? {
    guard let view = model.pool.existing(column.id), view.window === window else { return nil }
    let top = await ask(view, topPost).split(separator: " ")
    return Seen(post: String(top.first ?? ""), part: Double(top.last ?? "") ?? 0, text: await ask(view, "t.value"),
                caret: await ask(view, "t.selectionStart + ' ' + (document.activeElement === t)"),
                focus: (window.firstResponder as? NSView)?.isDescendant(of: view) == true, view: ObjectIdentifier(view), loads: loads.of(column.url.path))
}

var passed = 0, total = 0, kinds: [String: (Int, Int)] = [:]
func check(_ kind: String, _ problem: String?) {
    total += 1; passed += problem == nil ? 1 : 0
    kinds[kind, default: (0, 0)].0 += problem == nil ? 1 : 0; kinds[kind]!.1 += 1
    if verbose, let problem { print("  \(kind): \(problem)") }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
UserDefaults.standard.setVolatileDomain([AutoRefresh.defaultsKey: 0], forName: UserDefaults.argumentDomain)
Task { @MainActor in
    let model = AppModel(credentials: InMemoryCredentialStore([:]))
    for c in model.columns { model.remove(c) }
    var made = 0
    @MainActor func add() { made += 1; model.addColumn([Service.x, .instagram, .youtube].randomElement(using: &rng)!, feed: Feed(title: "c\(made)", path: "/c\(made)")) }
    for _ in 0..<5 { add() }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1900, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: DeckView().environmentObject(model))
    window.orderBack(nil)
    @MainActor func settle() async {
        for _ in 0..<100 {
            await pause(0.1)
            var ready = true
            for c in model.columns { if let v = model.pool.existing(c.id) { if await ask(v, "document.querySelectorAll('article').length > 5") != "1" { ready = false } } else { ready = false } }
            if ready { return }
        }
        print("harness: the columns did not load"); exit(2)
    }
    for round in 0..<30 {
        await settle()
        for c in model.columns {
            let v = model.pool.existing(c.id)!
            _ = await ask(v, "(document.querySelector('main, .wide') || document.scrollingElement).scrollTop = \(Int.random(in: 200...6000, using: &rng)); t.value = 'unsent \(round)'; 0")
        }
        let typing = model.columns.randomElement(using: &rng)!
        window.makeFirstResponder(model.pool.existing(typing.id))
        _ = await ask(model.pool.existing(typing.id)!, "t.focus(); t.setSelectionRange(3, 3); 0")
        await pause(0.3)
        var before: [UUID: Seen] = [:]
        for c in model.columns { before[c.id] = await look(c, model, window) }
        let act = ["remove", "add", "move"][round % 3]
        switch act {
        case "remove": model.remove(model.columns.filter { $0.id != typing.id }.randomElement(using: &rng)!)
        case "add": add()
        default: model.move(model.columns.randomElement(using: &rng)!, by: [-1, 1].randomElement(using: &rng)!)
        }
        await pause(0.8)
        for c in model.columns {
            guard let old = before[c.id] else { continue }
            guard let new = await look(c, model, window) else { check("\(act): page", "\(c.feed.title) is gone"); continue }
            check("\(act): page", new.view == old.view && new.loads == old.loads ? nil : "\(c.feed.title) was loaded again")
            check("\(act == "move" ? "move" : "width"): top post, \(layouts[Int(c.url.path.dropFirst(2))! % 5])", abs(new.place - old.place) < 0.1 ? nil : "\(c.feed.title) \(old.post) \(old.part) -> \(new.post) \(new.part)")
            check("\(act): unsent text and caret", new.text == old.text && new.caret == old.caret ? nil : "\(c.feed.title) \(old.text) \(old.caret) -> \(new.text) \(new.caret)")
            if old.focus { check("\(act): keyboard", new.focus ? nil : "\(c.feed.title) lost the keyboard to \(window.firstResponder.map { "\(type(of: $0))" } ?? "nothing")") }
        }
    }
    for (kind, k) in kinds.sorted(by: { $0.key < $1.key }) { print("  \(k.0)/\(k.1) \(kind)") }
    print("staying_columns_probe: \(passed)/\(total)")
    exit(passed == total ? 0 : 1)
}
app.run()
