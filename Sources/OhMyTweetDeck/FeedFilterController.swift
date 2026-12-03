import Foundation
import OhMyTweetDeckCore
import os
import WebKit

private let log = Logger(subsystem: "dev.unohee.OhMyTweetDeck", category: "FeedFilter")

/// Per-column state shown in the column header.
struct ColumnFilterState: Equatable {
    /// `active` (posts found), `inactive` (no post selector matched), `paused` (profile/permalink page).
    var status = "loading"
    var hidden = 0
}

/// Breaks the retain cycle WKUserContentController → handler → controller → web views.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: FeedFilterController?
    init(_ target: FeedFilterController) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.receive(message) }
    }
}

/// Bridges the Threads content script and the native filter: rules first, then (optionally) the
/// local Clef model, one post at a time. Verdicts go back to the page, which collapses posts.
@MainActor
final class FeedFilterController: ObservableObject {
    static let world = WKContentWorld.world(name: "omt")
    static let handlerName = "omtFeed"
    /// Pending model requests beyond this are dropped, oldest first.
    static let queueLimit = 50

    @Published private(set) var columns: [UUID: ColumnFilterState] = [:]
    /// nil: not checked or model stage off; false: the last request failed.
    @Published private(set) var clefOnline: Bool?
    @Published var rules: FilterRules {
        didSet {
            guard rules != oldValue else { return }
            persist()
            resetAll()
        }
    }
    @Published var saveError: String?

    let store: FilterRuleStore
    private var cache = VerdictCache()
    private var hiddenIDs: [UUID: Set<String>] = [:]
    private var views: [UUID: WeakView] = [:]
    private var queue: [(column: UUID, post: FeedPost)] = []
    private var running = false
    private var clefRetryAt = Date.distantPast
    /// Bumped on every reset so in-flight model answers for old rules are dropped.
    private var generation = 0
    private lazy var handler = WeakMessageHandler(self)

    private struct WeakView { weak var view: WKWebView? }

    init(store: FilterRuleStore) {
        self.store = store
        self.rules = store.load()
    }

    private func persist() {
        do { try store.save(rules); saveError = nil } catch { saveError = error.localizedDescription }
    }

    // MARK: Web view wiring

    /// Installs the content script and message handler on a Threads column's configuration.
    func install(in config: WKWebViewConfiguration) {
        let ucc = config.userContentController
        ucc.addUserScript(WKUserScript(source: threadsFilterScript, injectionTime: .atDocumentEnd,
                                       forMainFrameOnly: true, in: Self.world))
        ucc.add(handler, contentWorld: Self.world, name: Self.handlerName)
    }

    func attach(_ view: WKWebView, column: UUID) {
        views[column] = WeakView(view: view)
        if columns[column] == nil { columns[column] = ColumnFilterState() }
    }

    func detach(_ column: UUID) {
        views.removeValue(forKey: column)
        columns.removeValue(forKey: column)
        hiddenIDs.removeValue(forKey: column)
        queue.removeAll { $0.column == column }
    }

    // MARK: Messages from the page

    fileprivate func receive(_ message: WKScriptMessage) {
        // Only our own world, the top frame, on a Threads host.
        guard message.world == Self.world, message.frameInfo.isMainFrame,
              Self.isThreadsHost(message.frameInfo.securityOrigin.host),
              let view = message.webView,
              let column = views.first(where: { $0.value.view === view })?.key,
              let body = message.body as? [String: Any], let type = body["type"] as? String
        else { return }

        switch type {
        case "status":
            let status = body["status"] as? String ?? "unknown"
            columns[column, default: ColumnFilterState()].status = status
            log.info("column status \(status, privacy: .public)")
        case "posts":
            let posts = (body["posts"] as? [[String: Any]] ?? []).compactMap { d -> FeedPost? in
                guard let id = d["id"] as? String, let handle = d["handle"] as? String else { return nil }
                return FeedPost(id: id, handle: handle, text: d["text"] as? String ?? "")
            }
            handle(posts, column: column)
        case "block":
            if let handle = body["handle"] as? String { rules.block(handle) }
        default:
            break
        }
    }

    static func isThreadsHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return ["threads.com", "threads.net"].contains { h == $0 || h.hasSuffix("." + $0) }
    }

    private func handle(_ posts: [FeedPost], column: UUID) {
        var hides: [[String: Any]] = []
        var modelCount = 0
        for post in posts {
            let verdict = cache.get(post.cacheKey) ?? RuleEngine.evaluate(post, rules: rules)
            switch verdict {
            case .hide(let reason):
                cache.set(post.cacheKey, verdict)
                hides.append(Self.payload(post, reason: reason))
                hiddenIDs[column, default: []].insert(post.id)
            case .show:
                cache.set(post.cacheKey, verdict)
            case .needsModel:
                modelCount += 1
                enqueue(post, column: column)
            }
        }
        log.debug("posts \(posts.count) hidden \(hides.count) toModel \(modelCount)")
        updateCount(column)
        send(hides, to: column)
        runQueue()
    }

    // MARK: Clef queue

    private func enqueue(_ post: FeedPost, column: UUID) {
        guard Date() >= clefRetryAt else { return }  // offline: show it, retry with later posts
        queue.append((column, post))
        if queue.count > Self.queueLimit { queue.removeFirst(queue.count - Self.queueLimit) }
    }

    private func runQueue() {
        guard !running, !queue.isEmpty, rules.clef.enabled else { return }
        running = true
        // Newest first: the posts the reader is looking at now.
        let item = queue.removeLast()
        let classifier = ClefClassifier(settings: rules.clef)
        let generation = self.generation
        Task {
            let started = Date()
            let result = await classifier.classify(item.post)
            defer { running = false; runQueue() }
            guard generation == self.generation else { return }
            if let error = result.error {
                clefOnline = false
                clefRetryAt = Date().addingTimeInterval(30)
                queue.removeAll()
                log.error("clef failed: \(error.description, privacy: .public)")
                return
            }
            clefOnline = true
            cache.set(item.post.cacheKey, result.verdict)
            log.debug("clef \(Date().timeIntervalSince(started), format: .fixed(precision: 2))s hide=\(result.verdict.isHidden)")
            if case .hide(let reason) = result.verdict, views[item.column] != nil {
                hiddenIDs[item.column, default: []].insert(item.post.id)
                updateCount(item.column)
                send([Self.payload(item.post, reason: reason)], to: item.column)
            }
        }
    }

    /// `GET /health` of the configured Clef server.
    func checkClef() async -> Bool {
        let ok = await ClefClassifier(settings: rules.clef).health()
        clefOnline = ok
        if ok { clefRetryAt = .distantPast }
        return ok
    }

    // MARK: To the page

    private static func payload(_ post: FeedPost, reason: String) -> [String: Any] {
        ["id": post.id, "handle": post.handle, "hide": true, "reason": reason]
    }

    private func send(_ verdicts: [[String: Any]], to column: UUID) {
        guard !verdicts.isEmpty, let view = views[column]?.view else { return }
        view.callAsyncJavaScript("window.__omt && window.__omt.apply(list)", arguments: ["list": verdicts],
                                 in: nil, in: Self.world) { _ in }
    }

    private func updateCount(_ column: UUID) {
        columns[column, default: ColumnFilterState()].hidden = hiddenIDs[column]?.count ?? 0
    }

    /// Rules changed: drop every verdict and let each page re-send its posts.
    private func resetAll() {
        generation += 1
        cache.removeAll()
        queue.removeAll()
        hiddenIDs.removeAll()
        clefRetryAt = .distantPast
        if !rules.clef.enabled { clefOnline = nil }
        for (id, box) in views {
            columns[id]?.hidden = 0
            box.view?.callAsyncJavaScript("window.__omt && window.__omt.reset()", arguments: [:],
                                          in: nil, in: Self.world) { _ in }
        }
    }
}
