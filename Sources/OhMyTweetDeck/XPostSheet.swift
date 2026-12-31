import OhMyTweetDeckCore
import SwiftUI
import WebKit

/// Posts to X through the logged-in x.com session. Shows x.com's own intent composer
/// prefilled with the text; x.com's scripts sign and send the request. The app presses the
/// page's Post button once it is enabled, and the user can always press it themselves.
struct XPostSheet: View {
    let text: String
    /// JPEG to attach in x.com's composer before sending.
    var image: Data?
    let onFinish: (AppModel.OutcomeState) -> Void
    @StateObject private var driver = XComposeDriver()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(Color(rgb: Service.x.accentRGB)).frame(width: 8, height: 8)
                Text("Posting to X").font(.headline)
                Spacer()
                Text(driver.status).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()
            XComposeWebView(driver: driver, text: text, image: image)
                .frame(minWidth: 520, minHeight: 560)
            Divider()
            HStack {
                Button("Cancel") { onFinish(driver.cancelOutcome) }
                Spacer()
                Button("Mark as posted") { onFinish(.posted(nil)) }
                    .help("Use this if you pressed Post in the page and it went through")
            }
            .padding(10)
        }
        .onDisappear { driver.stop() }
        .onChange(of: driver.finished) { _, finished in
            if finished { onFinish(.posted(nil)) }
        }
    }
}

/// Drives the x.com intent page: attaches the image, presses the Post button at most once, and
/// feeds what the page shows and what the person does to `XPostTracker`, which decides the outcome.
@MainActor
final class XComposeDriver: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var status = "Loading x.com…"
    @Published var finished = false
    /// Set by the sheet before the web view loads.
    var text = ""
    var image: Data?
    /// `OMT_X_DRYRUN=1`: drive the page (text, attachment) but never press Post. For testing
    /// against the live site without publishing anything.
    let dryRun = ProcessInfo.processInfo.environment["OMT_X_DRYRUN"] == "1"
    /// Isolated from the page: the page cannot see or fake what is reported here.
    static let world = WKContentWorld.world(name: "omt-post")
    private enum AttachState { case none, pending, injected, ready }
    private var attach = AttachState.none
    private var attachTicks = 0
    /// Cleared when the attachment could not be confirmed: never auto-send a post missing its image.
    private var autoSend = true
    private var tracker = XPostTracker()
    private var timer: Timer?
    private var ticks = 0
    weak var webView: WKWebView?

    var cancelOutcome: AppModel.OutcomeState { tracker.outcome }

    func install(in config: WKWebViewConfiguration) {
        config.userContentController.addUserScript(WKUserScript(
            source: XWebIntent.actsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world))
        config.userContentController.add(self, contentWorld: Self.world, name: XWebIntent.actsHandler)
    }

    func start(_ webView: WKWebView) {
        self.webView = webView
        attach = image == nil ? .none : .pending
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private var isLoginPage: Bool {
        let path = webView?.url?.path ?? ""
        return path.contains("/login") || path.contains("/onboarding") || path.contains("/i/flow")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !isLoginPage, let act = (message.body as? String).flatMap(XPostTracker.Act.init) else { return }
        tracker.person(act)
    }

    private func tick() {
        guard let webView, !finished else { return }
        ticks += 1
        if isLoginPage {
            status = "Log in to X in this window"
            return
        }
        if attach == .pending || attach == .injected { stepAttachment(webView) }
        webView.evaluateJavaScript(XWebIntent.composerScript(text: text), in: nil, in: Self.world) { [weak self] result in
            let page = XPostTracker.Composer.decode((try? result.get()) as? String)
            Task { @MainActor in self?.handle(page) }
        }
    }

    /// Puts the image into the composer, then waits until x.com has uploaded it.
    private func stepAttachment(_ webView: WKWebView) {
        attachTicks += 1
        if attach == .pending, let image {
            status = "Attaching image…"
            let script = XWebIntent.attachScript(base64: image.base64EncodedString(), mimeType: "image/jpeg",
                                                 fileName: "image.jpg")
            webView.evaluateJavaScript(script) { [weak self] result, _ in
                Task { @MainActor in
                    guard let self, self.attach == .pending else { return }
                    if (result as? String) == "attached" { self.attach = .injected; self.attachTicks = 0 }
                    else if self.attachTicks > 40 { self.attach = .ready; self.autoSend = false }
                }
            }
        } else if attach == .injected {
            status = "Uploading image to X…"
            webView.evaluateJavaScript(XWebIntent.attachmentReadyScript) { [weak self] result, _ in
                Task { @MainActor in
                    guard let self, self.attach == .injected else { return }
                    if (result as? Bool) == true {
                        self.attach = .ready
                    } else if self.attachTicks > 120 {
                        self.attach = .ready
                        self.autoSend = false
                    }
                }
            }
        }
    }

    private func handle(_ page: XPostTracker.Composer?) {
        guard let webView, timer != nil else { return }
        let isAttaching = attach == .pending || attach == .injected
        let step = tracker.look(page, canPress: autoSend && !dryRun && !isAttaching)
        switch step {
        case .press:
            status = "Sending…"
            webView.evaluateJavaScript(XWebIntent.pressScript(text: text), in: nil, in: Self.world) { [weak self] result in
                // An error means the page moved on under the script, maybe because the press worked.
                let didPress = (try? result.get()).map { $0 as? Bool == true } ?? true
                Task { @MainActor in self?.tracker.pressed(didPress) }
            }
        case .posted: finish()
        case .sending: status = "Sending…"
        case .refused: status = "Still in the composer — check the page for an error"
        case .unclear: status = "Check your X profile: did the post go out?"
        case .loading, .disabled, .pressByHand, .otherText:
            if isAttaching { return }
            if dryRun {
                let draft = page?.isDraft == true ? "draft recognised" : "draft not recognised"
                status = "Dry run, not sending — button \(page?.button.rawValue ?? "unreadable"), \(draft)"
            } else if !autoSend {
                status = "Check the image in the page, then press Post"
            } else if step == .otherText {
                status = "The composer holds other text — check it, then press Post"
            } else if step == .disabled {
                status = "Post button disabled — check the text in the page"
            } else {
                status = step == .pressByHand || ticks > 30 ? "Press Post in the page" : "Waiting for composer…"
            }
        }
    }

    private func finish() {
        stop()
        status = "Posted"
        // Leave the page alone briefly so x.com finishes any follow-up requests before teardown.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.finished = true }
    }
}

struct XComposeWebView: NSViewRepresentable {
    let driver: XComposeDriver
    let text: String
    var image: Data?
    var url: URL { XWebIntent.composeURL(text: text) }

    func makeNSView(context: Context) -> WKWebView {
        driver.text = text
        driver.image = image
        let config = WebViewPool.makeConfiguration()
        driver.install(in: config)
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = deckUserAgent
        web.navigationDelegate = driver
        web.load(URLRequest(url: url))
        driver.start(web)
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.stopLoading()
    }
}
