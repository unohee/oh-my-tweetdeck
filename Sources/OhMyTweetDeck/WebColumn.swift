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
    private var recovery: [UUID: ColumnRecovery] = [:]
    private var lostPages: [UUID: URL] = [:]
    /// Columns with a refresh under way that unsent text still stops.
    private var draftSafeRefreshes: Set<UUID> = []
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
            Task { @MainActor in self?.tick() }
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
            let isRecovering = recovery[column.id]?.hasLostPage ?? false
            if view.url == nil, !isRecovering { load(view, id: column.id, url: column.url) }
            return view
        }
        homes[column.id] = column.url
        services[column.id] = column.service
        recovery[column.id] = ColumnRecovery()
        let view = makeView(column.id, service: column.service)
        load(view, id: column.id, url: column.url)
        return view
    }

    private func makeView(_ id: UUID, service: Service) -> WKWebView {
        let config = Self.makeConfiguration()
        config.userContentController.addUserScript(WKUserScript(
            source: AdBlockScript.source(enabled: AdBlock.isEnabled(in: .standard)),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.adWorld))
        config.userContentController.addUserScript(WKUserScript(
            source: ReadingPlace.script, injectionTime: .atDocumentStart, forMainFrameOnly: true,
            in: .world(name: ReadingPlace.worldName)))
        if service == .threads { feedFilter?.install(in: config) }
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = deckUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.uiDelegate = self
        view.navigationDelegate = self
        views[id] = view
        if service == .threads { feedFilter?.attach(view, column: id) }
        return view
    }

    func existing(_ id: UUID) -> WKWebView? { views[id] }

    func reload(_ column: Column, home: Bool) {
        guard let view = views[column.id] else { return }
        draftSafeRefreshes.remove(column.id)
        guard home else { return refresh(view, id: column.id) }
        lostPages.removeValue(forKey: column.id)
        if recovery[column.id]?.isSilent == true {
            load(replaceView(column.id) ?? view, id: column.id, url: column.url)
        } else {
            load(view, id: column.id, url: column.url)
        }
    }

    /// WebKit clears `url` when the web process dies, its history holds only pages that were shown,
    /// and reload() does nothing without a history.
    private func refresh(_ view: WKWebView, id: UUID) {
        if recovery[id]?.isSilent == true { return rebuild(id) }
        links[id] = nil
        let shown = view.backForwardList.currentItem?.url
        if let lost = lostPages[id], lost != shown {
            load(view, id: id, url: lost)
        } else if shown != nil {
            view.reload()
        } else if let home = homes[id] {
            load(view, id: id, url: home)
        }
    }

    private func refreshUnlessDraft(_ view: WKWebView, id: UUID) {
        draftSafeRefreshes.insert(id)
        refresh(view, id: id)
    }

    private func rebuild(_ id: UUID) {
        guard let old = views[id], let new = replaceView(id) else { return }
        lostPages[id] = old.url
        new.interactionState = old.interactionState
        if new.backForwardList.currentItem == nil { refresh(new, id: id) }
    }

    /// Measured 2027-01-01 on macOS 26.5: while a page script never returns, reload(), load() and
    /// stopLoading() all do nothing, and the page's process exits once its view is gone.
    private func replaceView(_ id: UUID) -> WKWebView? {
        guard let old = views[id], let service = services[id] else { return nil }
        old.navigationDelegate = nil
        old.uiDelegate = nil
        links[id] = nil
        draftSafeRefreshes.remove(id)
        recovery[id]?.answered()
        let new = makeView(id, service: service)
        if let container = old.superview {
            container.replaceSubview(old, with: new)
            WebColumnView.pin(new, to: container)
        }
        return new
    }

    func discard(_ id: UUID) {
        views.removeValue(forKey: id)?.stopLoading()
        pendingLoads.removeValue(forKey: id)
        feedFilter?.detach(id)
        homes.removeValue(forKey: id)
        lastLoad.removeValue(forKey: id)
        services.removeValue(forKey: id)
        links[id] = nil
        recovery.removeValue(forKey: id)
        lostPages.removeValue(forKey: id)
        draftSafeRefreshes.remove(id)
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
                        self.refreshUnlessDraft(view, id: id)
                    } else {
                        self.status.update(id) { $0.keptDraft = true }
                    }
                }
            }
        }
    }

    private func tick() {
        guard cookiesReady else { return }
        for (id, view) in views {
            recover(id, recovery[id]?.tick(isLoading: view.isLoading) ?? .none)
            guard let view = views[id], recovery[id]?.asks() == true else { continue }
            view.evaluateJavaScript("0") { [weak self, weak view] _, _ in
                Task { @MainActor in
                    guard let self, let view, self.views[id] === view else { return }
                    self.recovery[id]?.answered()
                }
            }
        }
        autoRefresh()
    }

    private func recover(_ id: UUID, _ step: ColumnRecovery.Step) {
        guard step != .none, let view = views[id] else { return }
        refreshLog.notice("recover \(String(describing: step), privacy: .public) \(self.homes[id]?.absoluteString ?? "-", privacy: .public)")
        switch step {
        case .none: break
        case .reload: refresh(view, id: id)
        case .rebuild: rebuild(id)
        case .loadIsOverdue:
            lastLoad[id] = Date()
            status.update(id) { $0.finished(at: Date()) }
        }
    }

    // MARK: Auto-refresh

    private func autoRefresh() {
        let interval = AutoRefresh.interval(in: .standard)
        guard interval > 0 else { return }
        let now = Date()
        for (id, view) in views {
            // Never loaded yet (or still waiting for cookies): nothing to refresh.
            guard let home = homes[id], let last = lastLoad[id], recovery[id]?.hasLostPage != true else { continue }
            let first = AutoRefresh.decide(interval: interval, lastLoad: last, now: now, isLoading: isLoading(view, id: id),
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
                        isLoading: self.isLoading(view, id: id), current: view.url, home: home,
                        page: AutoRefresh.PageState.decode(result as? String))
                    if decision == .refresh {
                        refreshLog.notice("refresh \(home.absoluteString, privacy: .public)")
                        self.refreshUnlessDraft(view, id: id)
                    } else {
                        refreshLog.debug("wait \(String(describing: decision), privacy: .public) \(home.absoluteString, privacy: .public) \(result as? String ?? "-", privacy: .public)")
                    }
                }
            }
        }
    }

    private func isLoading(_ view: WKWebView, id: UUID) -> Bool {
        view.isLoading && recovery[id]?.isLoadOverdue != true
    }

    private func id(of webView: WKWebView) -> UUID? {
        views.first { $0.value === webView }?.key
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let id = id(of: webView) else { return }
        recovery[id]?.loadStarted()
        status.update(id) { $0.started() }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let id = id(of: webView) else { return }
        recovery[id]?.pageShown()
        draftSafeRefreshes.remove(id)
        lostPages.removeValue(forKey: id)
        links[id, default: LinkFollower()].settled(on: webView.url)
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
        if !webView.isLoading {
            links[id, default: LinkFollower()].settled(on: webView.url)
            draftSafeRefreshes.remove(id)
        }
        status.update(id) { $0.ended(with: error, stillLoading: webView.isLoading) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page is gone and no didFinish/didFail follows: do not leave the spinner running.
        guard let id = id(of: webView) else { return }
        status.update(id) { $0.isLoading = false; $0.failed = true }
        lostPages[id] = webView.url ?? lostPages[id]
        let step = recovery[id]?.processDied() ?? .none
        // WebKit clears the page from the view only after this call.
        Task { @MainActor in self.recover(id, step) }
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
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
              let id = id(of: webView), let service = services[id] else { return decisionHandler(.allow) }
        let isClick = navigationAction.navigationType == .linkActivated
        if ![.reload, .other].contains(navigationAction.navigationType) { draftSafeRefreshes.remove(id) }
        guard let destination = links[id, default: LinkFollower()]
            .reroute(url, from: service, isClick: isClick, page: webView.url) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        open(destination, in: webView, id: id)
    }

    /// The new page replaces the old one once this allows it: the last moment to find text typed since the refresh began.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.canShowMIMEType else { return decisionHandler(.cancel) }
        guard navigationResponse.isForMainFrame, let id = id(of: webView), draftSafeRefreshes.contains(id) else { return decisionHandler(.allow) }
        webView.evaluateJavaScript(AutoRefresh.probeScript) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.draftSafeRefreshes.contains(id),
                      !AutoRefresh.allowsManualRefresh(AutoRefresh.PageState.decode(result as? String)) else { return decisionHandler(.allow) }
                decisionHandler(.cancel)
                self.status.update(id) { $0.keptDraft = true }
            }
        }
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
        attach(pool.webView(for: column), to: container)
        return container
    }

    /// SwiftUI also updates the view of a column that was just removed from the deck.
    func updateNSView(_ container: NSView, context: Context) {
        if let web = pool.existing(column.id), container.subviews.first !== web { attach(web, to: container) }
    }

    private func attach(_ web: WKWebView, to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        web.removeFromSuperview()
        container.addSubview(web)
        Self.pin(web, to: container)
    }

    static func pin(_ web: WKWebView, to container: NSView) {
        web.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
