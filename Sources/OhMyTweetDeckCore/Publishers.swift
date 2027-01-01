import Foundation

/// Result of a successful publish.
public struct PublishReceipt: Equatable, Sendable {
    public var service: Service
    /// Platform media/post id, when the route returns one.
    public var postID: String?
}

/// Sends a draft to one service.
public protocol Publisher: Sendable {
    var service: Service { get }
    /// Awaits `willPublish` right before the one request that makes the post public. A send that
    /// stops earlier has certainly not put the post out.
    func publish(_ draft: PostDraft, willPublish: @Sendable () async -> Void) async throws -> PublishReceipt
}

extension Publisher {
    public func publish(_ draft: PostDraft) async throws -> PublishReceipt {
        try await publish(draft, willPublish: {})
    }
}

public enum PublishError: Error, Equatable, CustomStringConvertible {
    case invalid([DraftProblem])
    case notConfigured(String)
    case containerFailed(String)
    case containerTimedOut
    /// The publish call got no usable answer and the service would not say what became of it.
    case unconfirmed(Service)
    case cancelled

    public var description: String {
        switch self {
        case .invalid(let problems): return problems.map(\.description).joined(separator: ", ")
        case .notConfigured(let what): return "Not configured: \(what)"
        case .containerFailed(let status): return "Media container failed: \(status)"
        case .containerTimedOut: return "Media container was not ready in time"
        case .unconfirmed(let service):
            return "May have been posted. Check \(service.displayName) before sending it again"
        case .cancelled: return "Cancelled"
        }
    }
}

/// Polling policy for Graph API media containers, injectable so tests do not sleep.
public struct ContainerPolling: Sendable {
    public var interval: Duration
    public var maxAttempts: Int
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(interval: Duration = .seconds(2), maxAttempts: Int = 30,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.interval = interval
        self.maxAttempts = maxAttempts
        self.sleep = sleep
    }
}

// MARK: - Threads

/// Official Threads API: create a container, wait until it is FINISHED, then publish.
/// Docs: https://developers.facebook.com/docs/threads/posts
public struct ThreadsPublisher: Publisher {
    public let service = Service.threads
    let userID: String
    let client: GraphClient
    let polling: ContainerPolling

    public static let defaultBase = URL(string: "https://graph.threads.com/v1.0")!

    public init(userID: String, accessToken: String, transport: HTTPTransport = URLSession.shared,
                base: URL = ThreadsPublisher.defaultBase, polling: ContainerPolling = ThreadsPublisher.defaultPolling) {
        self.userID = userID
        self.client = GraphClient(base: base, accessToken: accessToken, transport: transport)
        self.polling = polling
    }

    /// Docs suggest polling "once per minute, for no more than 5 minutes"; text containers are
    /// normally ready within seconds, so poll faster but for the same total budget.
    public static let defaultPolling = ContainerPolling(interval: .seconds(5), maxAttempts: 60)

    public func publish(_ draft: PostDraft, willPublish: @Sendable () async -> Void) async throws -> PublishReceipt {
        let problems = DraftValidator.problems(draft, for: .threads)
        guard problems.isEmpty else { throw PublishError.invalid(problems) }

        var form: [String: String] = [:]
        if !draft.text.isEmpty { form["text"] = draft.text }
        if let image = draft.imageURL {
            form["media_type"] = "IMAGE"
            form["image_url"] = image.absoluteString
        } else {
            form["media_type"] = "TEXT"
        }
        let container = try await client.post("\(userID)/threads", form: form)
        guard let containerID = container["id"] as? String else {
            throw PublishError.containerFailed("no container id")
        }
        try await waitUntilFinished(containerID, draft)
        await willPublish()
        let postID = try await client.publishContainer(
            containerID, path: "\(userID)/threads_publish", statusField: "status", service: .threads, polling: polling)
        return PublishReceipt(service: .threads, postID: postID)
    }

    private func waitUntilFinished(_ containerID: String, _ draft: PostDraft) async throws {
        for attempt in 0..<polling.maxAttempts {
            let status = try await client.get(containerID, query: ["fields": "status,error_message"])
            switch status["status"] as? String {
            case "FINISHED": return
            case "ERROR": throw PublishError.containerFailed(draft.withPictureToCheck(status["error_message"] as? String ?? "ERROR"))
            case "EXPIRED": throw PublishError.containerFailed(status["error_message"] as? String ?? "EXPIRED")
            default:
                if attempt + 1 < polling.maxAttempts { try await polling.sleep(polling.interval) }
            }
        }
        throw PublishError.containerTimedOut
    }
}

// MARK: - Instagram

/// Instagram API with Instagram Login (professional accounts only). Image posts only:
/// the image must be a public JPEG URL that Meta fetches.
/// Docs: https://developers.facebook.com/docs/instagram-platform/content-publishing
public struct InstagramPublisher: Publisher {
    public let service = Service.instagram
    let userID: String
    let client: GraphClient
    let polling: ContainerPolling

    public static let defaultBase = URL(string: "https://graph.instagram.com/v23.0")!

    /// "The media could not be fetched from this uri":
    /// https://developers.facebook.com/docs/instagram-platform/instagram-graph-api/reference/error-codes
    private static let unreadableMedia = 9004

    public init(userID: String, accessToken: String, transport: HTTPTransport = URLSession.shared,
                base: URL = InstagramPublisher.defaultBase, polling: ContainerPolling = .init()) {
        self.userID = userID
        self.client = GraphClient(base: base, accessToken: accessToken, transport: transport)
        self.polling = polling
    }

    public func publish(_ draft: PostDraft, willPublish: @Sendable () async -> Void) async throws -> PublishReceipt {
        let problems = DraftValidator.problems(draft, for: .instagram)
        guard problems.isEmpty, let image = draft.imageURL else { throw PublishError.invalid(problems) }

        let container: [String: Any]
        do {
            container = try await client.post("\(userID)/media", form: ["image_url": image.absoluteString, "caption": draft.text])
        } catch let error as GraphAPIError where error.code == Self.unreadableMedia {
            throw PublishError.containerFailed(draft.withPictureToCheck(error.message))
        }
        guard let containerID = container["id"] as? String else {
            throw PublishError.containerFailed("no container id")
        }
        for attempt in 0..<polling.maxAttempts {
            let status = try await client.get(containerID, query: ["fields": "status_code"])
            let code = status["status_code"] as? String
            if code == "FINISHED" { break }
            if code == "ERROR" { throw PublishError.containerFailed(draft.withPictureToCheck("ERROR")) }
            if code == "EXPIRED" { throw PublishError.containerFailed("EXPIRED") }
            if attempt + 1 == polling.maxAttempts { throw PublishError.containerTimedOut }
            try await polling.sleep(polling.interval)
        }
        await willPublish()
        let postID = try await client.publishContainer(
            containerID, path: "\(userID)/media_publish", statusField: "status_code", service: .instagram, polling: polling)
        return PublishReceipt(service: .instagram, postID: postID)
    }
}

private extension PostDraft {
    /// `reason` and the address that the service was told to fetch, for the person to open.
    func withPictureToCheck(_ reason: String) -> String {
        guard let imageURL else { return reason }
        return "\(reason). Check that anyone can open \(imageURL.absoluteString)" + (attachment == nil ? "" : " (Public URL in Accounts)")
    }
}

extension GraphClient {
    /// How long the container is watched before "not published" is believed: the service may still
    /// be working on a request whose connection was lost.
    private static let settleTime = Duration.seconds(30)

    /// Publishes a finished container and returns the post id, or nil when the post is confirmed
    /// but its id was lost. Any answer without an id proves nothing (the connection can drop after
    /// the post went out), so the container's own status decides. The publish call is never
    /// repeated: Instagram does not document what a second one does.
    /// Statuses: https://developers.facebook.com/docs/threads/troubleshooting and
    /// https://developers.facebook.com/docs/instagram-platform/content-publishing
    func publishContainer(_ containerID: String, path: String, statusField: String, service: Service,
                          polling: ContainerPolling) async throws -> String? {
        let failure: Error
        do {
            if let id = try await post(path, form: ["creation_id": containerID])["id"] as? String { return id }
            failure = PublishError.containerFailed("the service returned no post id")
        } catch {
            failure = error
        }
        let rejected = (failure as? GraphAPIError)?.isRejection ?? false
        var last: String?
        let settleReads = 1 + min(Self.settleTime / max(polling.interval, .milliseconds(1)), Double(polling.maxAttempts - 1))
        for read in 0..<(rejected ? 1 : max(1, Int(settleReads))) {
            if read > 0 { try? await polling.sleep(polling.interval) }
            last = try? await get(containerID, query: ["fields": statusField])[statusField] as? String
            if last == "PUBLISHED" { return nil }
        }
        if rejected || ["FINISHED", "ERROR", "EXPIRED"].contains(last) { throw failure }
        throw PublishError.unconfirmed(service)
    }
}

// MARK: - X

/// X has no free posting API, so the app posts through the user's logged-in x.com session:
/// it opens the web intent composer prefilled with the text, and x.com's own scripts send
/// the request (including the signed transaction header). This type only builds the URL
/// and the in-page scripts; the app drives them in a visible web view.
public enum XWebIntent {
    public static func composeURL(text: String) -> URL {
        var components = URLComponents(string: "https://x.com/intent/post")!
        components.queryItems = [URLQueryItem(name: "text", value: text)]
        // URLComponents leaves '+' and '&'-safe chars; encode '+' so x.com does not read it as space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Selectors for the composer's send button. Read from the live DOM; x.com changes them,
    /// so the app treats "not found" as "let the user click it".
    public static let sendButtonSelectors = [
        "[data-testid=\"tweetButton\"]",
        "[data-testid=\"tweetButtonInline\"]",
    ]

    /// JS that looks at the composer once; decodes as `XPostTracker.Composer`.
    public static func composerScript(text: String) -> String {
        "(() => { \(composerHelpers(text: text)) return JSON.stringify(look()); })()"
    }

    /// JS that presses Post, once, if the composer holds exactly `text` and nobody pressed it yet.
    /// Returns whether it did. Runs in the world of `actsScript`.
    public static func pressScript(text: String) -> String {
        """
        (() => {
          \(composerHelpers(text: text))
          const page = look();
          if (window.__omtPressed || page.button !== 'ready' || !page.isDraft) return false;
          window.__omtPressed = true;
          button().click();
          return true;
        })()
        """
    }

    /// Name of the message handler `actsScript` reports to.
    public static let actsHandler = "omtPost"

    /// Content script that reports what the person does in the page as an `XPostTracker.Act`.
    public static var actsScript: String {
        """
        (() => {
          const sels = \(jsArrayLiteral(sendButtonSelectors)).join(',');
          const tell = act => window.webkit.messageHandlers.\(actsHandler).postMessage(act);
          const button = e => e.target && e.target.closest && e.target.closest(sels);
          const pressed = () => { window.__omtPressed = true; tell('post'); };
          const on = (type, act) => window.addEventListener(type, e => { if (e.isTrusted) act(e); }, true);
          on('pointerdown', e => { if (!button(e)) tell('other'); });
          on('click', e => {
            const b = button(e);
            if (b && !b.disabled && b.getAttribute('aria-disabled') !== 'true') pressed();
          });
          on('keydown', e => {
            if (['Shift', 'Control', 'Alt', 'Meta'].includes(e.key) || button(e)) return;
            if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) pressed(); else tell('other');
          });
        })()
        """
    }

    private static func composerHelpers(text: String) -> String {
        """
        const sels = \(jsArrayLiteral(sendButtonSelectors));
        const button = () => { for (const s of sels) { const b = document.querySelector(s); if (b) return b; } return null; };
        const draft = \(jsArrayLiteral([text]))[0];
        const solid = s => (s || '').normalize('NFC').replace(/\\s+/g, '');
        const letters = s => solid(s).replace(/[^\\p{L}\\p{N}]/gu, '');
        const key = letters(draft) ? letters : solid;
        const wanted = key(draft);
        const look = () => {
          const named = [...document.querySelectorAll('[data-testid^="tweetTextarea_"], [role="textbox"]')];
          const editable = named.filter(e => e.isContentEditable);
          const editors = editable.length ? editable : named;
          const texts = editors.map(e => key(e.innerText));
          const typed = editable.some(e => e.closest('[data-testid^="tweetTextarea_"]') && solid(e.innerText));
          const media = !!document.querySelector('[data-testid="attachments"] :is(img, [style*="background-image"])');
          const b = button();
          return {
            button: !b ? 'missing' : b.disabled || b.getAttribute('aria-disabled') === 'true' ? 'disabled' : 'ready',
            isDraft: wanted ? texts.includes(wanted) : media && !typed,
            hasDraft: wanted ? texts.some(t => t.includes(wanted.slice(0, 40))) : media,
            hasContent: typed || media,
          };
        };
        """
    }

    /// Selectors for the composer's hidden media input, newest first. Live-site values; may rot.
    public static let fileInputSelectors = [
        "input[data-testid=\"fileInput\"]",
        "input[type=\"file\"][accept*=\"image\"]",
    ]

    /// JS that puts one file into the composer's media input, as a drop from Finder would.
    /// Returns "attached", or "missing" while the composer has not rendered its input yet.
    public static func attachScript(base64: String, mimeType: String, fileName: String) -> String {
        """
        (() => {
          const sels = \(jsArrayLiteral(fileInputSelectors));
          let input = null;
          for (const s of sels) { input = document.querySelector(s); if (input) break; }
          if (!input) return 'missing';
          const bin = atob(\(jsArrayLiteral([base64]))[0]);
          const bytes = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
          const file = new File([bytes], \(jsArrayLiteral([fileName]))[0], { type: \(jsArrayLiteral([mimeType]))[0] });
          const dt = new DataTransfer();
          dt.items.add(file);
          input.files = dt.files;
          input.dispatchEvent(new Event('change', { bubbles: true }));
          return 'attached';
        })()
        """
    }

    /// JS returning true once the composer shows the attached image and no upload progress.
    public static var attachmentReadyScript: String {
        """
        (() => {
          const box = document.querySelector('[data-testid="attachments"]');
          if (!box || !box.querySelector('img, [style*="background-image"]')) return false;
          return !box.querySelector('[role="progressbar"]');
        })()
        """
    }

    /// Encodes strings as a JS array literal via JSON, so quotes and newlines cannot break out.
    static func jsArrayLiteral(_ values: [String]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: values)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Fan-out

/// Outcome of a cross-post for one service.
public enum PostOutcome: Sendable {
    case posted(PublishReceipt)
    /// The post may be out: the service took the request but its answer was lost.
    case unconfirmed(String)
    case failed(String)
}

/// Sends one draft to several publishers concurrently. A failure on one service never
/// blocks the others; every target gets an outcome.
public struct CrossPoster: Sendable {
    public init() {}

    /// `willPublish` is awaited for each service right before its post may become public.
    public func post(_ draft: PostDraft, using publishers: [Publisher],
                     willPublish: @escaping @Sendable (Service) async -> Void = { _ in }) async -> [Service: PostOutcome] {
        let selected = publishers.filter { draft.targets.contains($0.service) }
        var outcomes: [Service: PostOutcome] = [:]
        for missing in draft.targets.subtracting(selected.map(\.service)) {
            outcomes[missing] = .failed(PublishError.notConfigured(missing.displayName).description)
        }
        await withTaskGroup(of: (Service, PostOutcome).self) { group in
            for publisher in selected {
                group.addTask {
                    do {
                        return (publisher.service, .posted(try await publisher.publish(draft) { await willPublish(publisher.service) }))
                    } catch let error as PublishError where error == .unconfirmed(publisher.service) {
                        return (publisher.service, .unconfirmed(error.description))
                    } catch {
                        return (publisher.service, .failed(String(describing: error)))
                    }
                }
            }
            for await (service, outcome) in group { outcomes[service] = outcome }
        }
        return outcomes
    }
}
