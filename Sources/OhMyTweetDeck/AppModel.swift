import Foundation
import OhMyTweetDeckCore
import SwiftUI

let bundleID = Bundle.main.bundleIdentifier ?? "dev.unohee.OhMyTweetDeck"

/// App state: the column layout, the composer draft and the last cross-post outcomes.
@MainActor
final class AppModel: ObservableObject {
    @Published var columns: [Column] {
        didSet { persist() }
    }
    @Published var draftText = "" { didSet { draftChanged() } }
    @Published var draftImageURL = "" { didSet { draftChanged() } }
    /// Local image file chosen in the compose panel.
    @Published var draftAttachment: URL? { didSet { draftChanged() } }
    @Published var isRewriting = false
    @Published var rewriteError: String?
    /// Text before the last AI rewrite, for Undo.
    @Published var textBeforeRewrite: String?
    /// Selected services and the result of each send. Decides what a retry sends.
    @Published private(set) var session = CrossPostSession()
    /// Bumped each time the compose panel is shown so the editor takes focus.
    @Published var composeFocusRequest = 0
    /// Non-nil while the X web composer sheet is shown.
    @Published var pendingXPost: PendingXPost? {
        didSet {
            // Closed without a result from the sheet: nobody knows whether it went out.
            if oldValue != nil, pendingXPost == nil { finish(.x, .unconfirmed(PublishError.unconfirmed(.x).description)) }
        }
    }
    @Published var saveError: String?
    /// Settings page to show next time the Settings window appears (`SettingsView.Page` raw value).
    @Published var settingsPageRequest: String?

    let pool = WebViewPool()
    let feedFilter = FeedFilterController(store: .standard(bundleID: bundleID))
    /// Spotlight-style compose panel (⌘N).
    private(set) lazy var composePanel = ComposePanelController(model: self)
    let store: ColumnStore
    let credentials: CredentialStore

    typealias OutcomeState = CrossPostSession.State

    struct PendingXPost: Identifiable {
        let id = UUID()
        let text: String
        /// JPEG of the attachment, put into x.com's composer.
        let image: Data?
    }

    init(store: ColumnStore = .standard(bundleID: bundleID),
         credentials: CredentialStore = KeychainCredentialStore(service: bundleID)) {
        self.store = store
        self.credentials = credentials
        self.columns = store.load()
        pool.feedFilter = feedFilter
        let vault = pool.vault
        AppDelegate.flushOnQuit = { await vault.saveNow() }
    }

    private func persist() {
        do { try store.save(columns); saveError = nil } catch { saveError = error.localizedDescription }
    }

    // MARK: Columns

    func addColumn(_ service: Service, feed: Feed) {
        columns.append(Column(service: service, feed: feed))
    }

    func remove(_ column: Column) {
        pool.discard(column.id)
        columns.removeAll { $0.id == column.id }
    }

    func move(_ column: Column, by offset: Int) {
        guard let index = columns.firstIndex(of: column) else { return }
        let target = index + offset
        guard columns.indices.contains(target) else { return }
        columns.swapAt(index, target)
    }

    // MARK: Composer

    var targets: Set<Service> { session.targets }
    var outcomes: [Service: OutcomeState] { session.outcomes }
    var isPosting: Bool { session.isPosting }

    func toggleTarget(_ service: Service) { session.toggle(service) }

    private func draftChanged() {
        if draftText.isEmpty, draftImageURL.isEmpty, draftAttachment == nil { session.draftEmptied() }
    }

    var draft: PostDraft {
        let trimmed = draftImageURL.trimmingCharacters(in: .whitespaces)
        return PostDraft(text: draftText, imageURL: trimmed.isEmpty ? nil : URL(string: trimmed),
                         attachment: draftAttachment, targets: targets)
    }

    func problems(for service: Service) -> [DraftProblem] {
        DraftValidator.problems(draft, for: service, canUpload: credentials.objectStorage != nil)
    }

    func isConfigured(_ service: Service) -> Bool {
        switch service {
        case .x: return true // web session; login state is checked in the sheet
        case .threads: return credentials.get(.threadsUserID) != nil && credentials.get(.threadsAccessToken) != nil
        case .instagram: return credentials.get(.instagramUserID) != nil && credentials.get(.instagramAccessToken) != nil
        case .youtube: return false
        }
    }

    var canPost: Bool {
        !isPosting && !targets.isEmpty && targets.allSatisfy { problems(for: $0).isEmpty && isConfigured($0) }
    }

    /// Sends the draft: API services in parallel, X through the visible web composer sheet.
    /// A local attachment is re-encoded as JPEG once; X gets the bytes, Threads and Instagram
    /// get a public URL after it is uploaded to the user's object storage.
    func post() {
        guard canPost else { return }
        var draft = self.draft
        draft.targets = session.begin()
        let apiTargets = draft.targets.subtracting([.x])
        let publishers = credentials.configuredAPIPublishers()
        let storage = credentials.objectStorage

        Task { [draft] in
            var image: Data?
            if let file = draft.attachment {
                do {
                    image = try await Task.detached { try ImageEncoding.jpeg(from: file) }.value
                } catch {
                    for service in draft.targets { finish(service, .failed("Could not read the image file")) }
                    return
                }
            }
            if draft.targets.contains(.x) { pendingXPost = PendingXPost(text: draft.text, image: image) }

            guard !apiTargets.isEmpty else { return }
            var apiDraft = draft
            apiDraft.targets = apiTargets
            apiDraft.attachment = nil
            if apiDraft.imageURL == nil, let image, let storage {
                do {
                    apiDraft.imageURL = try await ObjectStorageUploader(config: storage)
                        .upload(image, key: ObjectStorageUploader.attachmentKey(), contentType: "image/jpeg")
                } catch {
                    for service in apiTargets { finish(service, .failed("\(error)")) }
                    return
                }
            }
            let results = await CrossPoster().post(apiDraft, using: publishers)
            for (service, outcome) in results { finish(service, OutcomeState(outcome)) }
        }
    }

    // MARK: AI rewrite

    var canRewrite: Bool {
        credentials.aiProvider != nil && !isRewriting
            && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func rewrite(_ mode: DraftRewrite) {
        guard canRewrite, let provider = credentials.aiProvider else { return }
        let original = draftText
        isRewriting = true
        rewriteError = nil
        Task {
            defer { isRewriting = false }
            do {
                let result = try await DraftAssistant(provider: provider).rewrite(original, mode, limit: rewriteLimit)
                guard !result.isEmpty, draftText == original else { return }  // user kept typing: keep theirs
                textBeforeRewrite = original
                draftText = result
            } catch {
                rewriteError = "\(error)"
            }
        }
    }

    func undoRewrite() {
        guard let previous = textBeforeRewrite else { return }
        draftText = previous
        textBeforeRewrite = nil
    }

    /// Tightest budget among the selected services, in plain characters. X weighs CJK as two,
    /// so its budget halves for such drafts.
    private var rewriteLimit: Int? {
        targets.map { service -> Int in
            guard service == .x else { return service.maxLength }
            let weighted = TextMetrics.length(of: draftText, for: .x)
            return weighted > draftText.count ? service.maxLength / 2 : service.maxLength
        }.min()
    }

    func finishXPost(_ state: OutcomeState) {
        finish(.x, state)
        pendingXPost = nil
    }

    /// Clears the draft only when every service it was meant for has it, so the rest can be retried.
    private func finish(_ service: Service, _ state: OutcomeState) {
        guard session.finish(service, state) else { return }
        draftText = ""
        draftImageURL = ""
        draftAttachment = nil
        textBeforeRewrite = nil
    }
}
