import AppKit
import OhMyTweetDeckCore
import SwiftUI
import WebKit
import os

private let refreshLog = Logger(subsystem: bundleID, category: "auto-refresh")

/// Desktop Safari UA. Measured 2026-11-24: with it all three sites render their responsive
/// narrow layout without "open the app" interstitials (the iPhone UA adds them).
let deckUserAgent =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"

@MainActor
final class RefreshStatus: ObservableObject {
    @Published private(set) var columns: [UUID: LoadState] = [:]

    func update(_ id: UUID, _ change: (inout LoadState) -> Void) { change(&columns[id, default: LoadState()]) }
    func remove(_ id: UUID) { columns.removeValue(forKey: id) }
}

/// Owns one WKWebView per column so SwiftUI re-renders never reload a feed, and so every
/// web view shares the default (persistent) data store: logging in once per service is enough.
@MainActor
final class WebViewPool: NSObject, WKUIDelegate, WKNavigationDelegate {
    private var views: [UUID: WKWebView] = [:]
    let vault = CookieVault()
    /// Collapses filtered posts in Threads columns. Set by AppModel.
    var feedFilter: FeedFilterController?
    private var pendingLoads: [UUID: URL] = [:]
    private var cookiesReady = false
    /// Column home URLs, for the auto-refresh "still on home" check.
    private var homes: [UUID: URL] = [:]
    /// When each column last finished (or failed) a page load.
    private var lastLoad: [UUID: Date] = [:]
    private var refreshTimer: Timer?
    private var services: [UUID: Service] = [:]
    private var links: [UUID: LinkFollower] = [:]
    let status = RefreshStatus()

    override init() {
        super.init()
        Task { @MainActor in
            await vault.restore()
            cookiesReady = true
            // Feeds were created while cookies were still being restored: load them now.
            for (id, url) in pendingLoads { views[id]?.load(URLRequest(url: url)) }
            pendingLoads.removeAll()
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: AutoRefresh.tick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autoRefreshTick() }
        }
    }

    private func load(_ view: WKWebView, id: UUID, url: URL) {
        links[id] = nil
        if cookiesReady { view.load(URLRequest(url: url)) } else { pendingLoads[id] = url }
    }

    static let adWorld = WKContentWorld.world(name: AdBlockScript.worldName)

    /// Pushes the "hide ads" switch to every open column (new pages also get it in `didFinish`).
    func applyAdBlock() {
        for view in views.values { applyAdBlock(to: view) }
    }

    private func applyAdBlock(to view: WKWebView) {
        let on = AdBlock.isEnabled(in: .standard)
        view.callAsyncJavaScript("window.__omtAds && window.__omtAds.setEnabled(on)", arguments: ["on": on],
                                 in: nil, in: Self.adWorld) { _ in }
    }

    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        return config
    }

    func webView(for column: Column) -> WKWebView {
        if let view = views[column.id] {
            if view.url == nil { load(view, id: column.id, url: column.url) }
            return view
        }
        let config = Self.makeConfiguration()
        config.userContentController.addUserScript(WKUserScript(
            source: AdBlockScript.source(enabled: AdBlock.isEnabled(in: .standard)),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.adWorld))
        if column.service == .threads { feedFilter?.install(in: config) }
        let view = ColumnWebView(frame: .zero, configuration: config)
        view.onUserInput = { [weak self, id = column.id] in self?.links[id]?.userActed() }
        view.customUserAgent = deckUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.uiDelegate = self
        view.navigationDelegate = self
        views[column.id] = view
        if column.service == .threads { feedFilter?.attach(view, column: column.id) }
        homes[column.id] = column.url
        services[column.id] = column.service
        load(view, id: column.id, url: column.url)
        return view
    }

    func existing(_ id: UUID) -> WKWebView? { views[id] }

    func reload(_ column: Column, home: Bool) {
        guard let view = views[column.id] else { return }
        if home { load(view, id: column.id, url: column.url) } else { refresh(view, id: column.id) }
    }

    /// Reloads the page a column shows. A first load that failed leaves no URL, and reload()
    /// would then do nothing, so such a column loads its home page.
    private func refresh(_ view: WKWebView, id: UUID) {
        links[id] = nil
        if view.url != nil { view.reload() } else if let home = homes[id] { load(view, id: id, url: home) }
    }

    func discard(_ id: UUID) {
        views.removeValue(forKey: id)?.stopLoading()
        feedFilter?.detach(id)
        homes.removeValue(forKey: id)
        lastLoad.removeValue(forKey: id)
        services.removeValue(forKey: id)
        links[id] = nil
        status.remove(id)
    }

    func reloadAll() {
        guard cookiesReady else { return }
        for (id, view) in views {
            guard view.url != nil else { refresh(view, id: id); continue }
            view.evaluateJavaScript(AutoRefresh.probeScript) { [weak self, weak view] result, _ in
                Task { @MainActor in
                    guard let self, let view, self.views[id] === view else { return }
                    if AutoRefresh.allowsManualRefresh(AutoRefresh.PageState.decode(result as? String)) {
                        self.refresh(view, id: id)
                    } else {
                        self.status.update(id) { $0.keptDraft = true }
                    }
                }
            }
        }
    }

    // MARK: Auto-refresh

    private func autoRefreshTick() {
        let interval = AutoRefresh.interval(in: .standard)
        guard interval > 0, cookiesReady else { return }
        let now = Date()
        for (id, view) in views {
            // Never loaded yet (or still waiting for cookies): nothing to refresh.
            guard let home = homes[id], let last = lastLoad[id] else { continue }
            let first = AutoRefresh.decide(interval: interval, lastLoad: last, now: now, isLoading: view.isLoading,
                                           current: view.url, home: home, page: nil)
            guard first == .unknownPage else {
                refreshLog.debug("skip \(String(describing: first), privacy: .public) \(home.absoluteString, privacy: .public) at \(view.url?.absoluteString ?? "-", privacy: .public)")
                continue
            }
            view.evaluateJavaScript(AutoRefresh.probeScript) { [weak self, weak view] result, _ in
                Task { @MainActor in
                    guard let self, let view, self.views[id] === view else { return }
                    let decision = AutoRefresh.decide(
                        interval: AutoRefresh.interval(in: .standard), lastLoad: self.lastLoad[id], now: Date(),
                        isLoading: view.isLoading, current: view.url, home: home,
                        page: AutoRefresh.PageState.decode(result as? String))
                    if decision == .refresh {
                        refreshLog.notice("refresh \(home.absoluteString, privacy: .public)")
                        self.refresh(view, id: id)
                    } else {
                        refreshLog.debug("wait \(String(describing: decision), privacy: .public) \(home.absoluteString, privacy: .public) \(result as? String ?? "-", privacy: .public)")
                    }
                }
            }
        }
    }

    private func id(of webView: WKWebView) -> UUID? {
        views.first { $0.value === webView }?.key
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let id = id(of: webView) { status.update(id) { $0.started() } }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let id = id(of: webView) { links[id]?.pageShown() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let id = id(of: webView) {
            lastLoad[id] = Date()
            status.update(id) { $0.finished(at: Date()) }
        }
        // The script baked in the switch at column creation; the reader may have flipped it since.
        applyAdBlock(to: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadEnded(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadEnded(webView, error)
    }

    private func loadEnded(_ webView: WKWebView, _ error: Error) {
        guard let id = id(of: webView) else { return }
        // Offline at launch: a later tick retries, which is how the column recovers.
        lastLoad[id] = Date()
        if !webView.isLoading { links[id]?.loadFailed() }
        status.update(id) { $0.ended(with: error, stillLoading: webView.isLoading) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page is gone and no didFinish/didFail follows: do not leave the spinner running.
        if let id = id(of: webView) { status.update(id) { $0.isLoading = false; $0.failed = true } }
    }

    // target=_blank and window.open: keep the deck's own pages in the column (login popups,
    // permalinks); send everything else to the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let id = id(of: webView), let service = services[id] {
            open(LinkPolicy.destination(for: url, from: service), in: webView, id: id)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // New windows (no target frame) are handled by createWebViewWith.
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
              let id = id(of: webView), let service = services[id] else { return decisionHandler(.allow) }
        let isClick = navigationAction.navigationType == .linkActivated
        guard let destination = links[id, default: LinkFollower()]
            .reroute(url, from: service, isClick: isClick, page: webView.url) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        open(destination, in: webView, id: id)
    }

    private func open(_ destination: LinkPolicy.Destination, in webView: WKWebView, id: UUID) {
        switch destination {
        case .column(let page):
            links[id, default: LinkFollower()].willLoadLink()
            webView.load(URLRequest(url: page))
        case .browser(let page): NSWorkspace.shared.open(page)
        case .ignore: break
        }
    }
}

/// Hosts a pooled WKWebView inside SwiftUI.
struct WebColumnView: NSViewRepresentable {
    let column: Column
    let pool: WebViewPool

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if container.subviews.first !== pool.existing(column.id) { attach(to: container) }
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let web = pool.webView(for: column)
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
