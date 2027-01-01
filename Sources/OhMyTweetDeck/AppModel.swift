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
    @Published var draftText = "" {
        didSet {
            updateRewriteError()
            draftChanged()
        }
    }
    @Published var draftImageURL = "" { didSet { draftChanged() } }
    /// Local image file chosen in the compose panel.
    @Published var draftAttachment: URL? {
        didSet {
            draftChanged()
            saveDraft()
        }
    }
    @Published var isRewriting = false
    @Published var rewriteError: String?
    /// Text before the last AI rewrite, for Undo.
    @Published var textBeforeRewrite: String?
    @Published private(set) var session = CrossPostSession()
    /// Bumped each time the compose panel is shown so the editor takes focus.
    @Published var composeFocusRequest = 0
    /// Non-nil while the X web composer sheet is shown.
    @Published var pendingXPost: PendingXPost? {
        didSet {
            if oldValue != nil, pendingXPost == nil { finish(.x, .unconfirmed(PublishError.unconfirmed(.x).description)) }
        }
    }
    @Published var saveError: String?
    @Published private(set) var draftSaveError: String?
    /// Settings page to show next time the Settings window appears (`SettingsView.Page` raw value).
    @Published var settingsPageRequest: String?

    let pool = WebViewPool()
    let feedFilter = FeedFilterController(store: .standard(bundleID: bundleID))
    /// Spotlight-style compose panel (⌘N).
    private(set) lazy var composePanel = ComposePanelController(model: self)
    let store: ColumnStore
    let credentials: CredentialStore
    private let drafts: DraftStore
    private var draftSave: Task<Void, Never>?
    private var changedRewrite: (draft: String, rewrite: String)?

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
        self.drafts = DraftStore(folder: store.fileURL.deletingLastPathComponent())
        self.columns = store.load()
        pool.feedFilter = feedFilter
        if let saved = drafts.load() {
            // Unlike a plain property, a @Published one runs its observers when assigned in init.
            _draftText = Published(initialValue: saved.text)
            _draftImageURL = Published(initialValue: saved.imageAddress)
            _draftAttachment = Published(initialValue: saved.attachment)
            _session = Published(initialValue: saved.session)
        }
        let vault = pool.vault
        AppDelegate.flushOnQuit = { [weak self] in
            self?.saveDraft()
            self?.drafts.removeUnusedPictures()
            await vault.saveNow()
        }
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

    func toggleTarget(_ service: Service) {
        session.toggle(service)
        saveDraft()
    }

    var isDraftEmpty: Bool { draftText.isEmpty && draftImageURL.isEmpty && draftAttachment == nil }

    private func draftChanged() {
        if isDraftEmpty {
            session.draftEmptied()
            saveDraft()
        } else if draftSave == nil {
            draftSave = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.saveDraft() }
            }
        }
    }

    private func saveDraft() {
        draftSave?.cancel()
        draftSave = nil
        do {
            try drafts.save(SavedDraft(text: draftText, imageAddress: draftImageURL, attachment: draftAttachment, session: session))
            draftSaveError = nil
        } catch {
            draftSaveError = error.localizedDescription
        }
    }

    private func willPublish(to service: Service) {
        session.willPublish(to: service)
        saveDraft()
        if draftSaveError != nil { try? drafts.clear() }
    }

    var draft: PostDraft {
        PostDraft(text: draftText, typedImageAddress: draftImageURL, attachment: draftAttachment, targets: targets)
    }

    func problems(for service: Service) -> [DraftProblem] {
        let storage = credentials.accounts.storage
        return DraftValidator.problems(draft, for: service, canUpload: storage.value != nil, storageProblem: storage.problem)
    }

    func isConfigured(_ service: Service) -> Bool {
        switch service {
        case .x: return true // web session; login state is checked in the sheet
        case .threads: return credentials.accounts.threads.value != nil
        case .instagram: return credentials.accounts.instagram.value != nil
        case .youtube: return false
        }
    }

    /// Why a service that is not configured cannot be posted to.
    func setupProblem(for service: Service) -> String {
        let problem = service == .threads ? credentials.accounts.threads.problem : credentials.accounts.instagram.problem
        return problem.map { "\($0), see Accounts" } ?? "add API credentials in Accounts"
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
        rewriteError = nil
        saveDraft()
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
            if draft.targets.contains(.x) {
                willPublish(to: .x)
                pendingXPost = PendingXPost(text: draft.text, image: image)
            }

            guard !apiTargets.isEmpty else { return }
            var apiDraft = draft
            apiDraft.attachment = nil
            var uploaded: (uploader: ObjectStorageUploader, url: URL)?
            if apiDraft.imageURL == nil, let image, let storage {
                do {
                    let uploader = ObjectStorageUploader(config: storage)
                    let url = try await uploader.upload(image, key: ObjectStorageUploader.attachmentKey(), contentType: "image/jpeg")
                    apiDraft.imageURL = url
                    uploaded = (uploader, url)
                } catch {
                    for service in apiTargets { finish(service, .failed("\(error)")) }
                    return
                }
            }
            for service in apiTargets {
                apiDraft.targets = [service]
                Task { [apiDraft, uploaded] in
                    let results = await CrossPoster().post(apiDraft, using: publishers) { await self.willPublish(to: $0) }
                    for (service, outcome) in results {
                        var state = OutcomeState(outcome)
                        if case .failed = state, let uploaded, let why = await uploaded.uploader.readingProblem(uploaded.url) { state = .failed(why) }
                        finish(service, state)
                    }
                }
            }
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
                guard draftText == original else { return }  // user kept typing: keep theirs
                textBeforeRewrite = original
                draftText = result
                changedRewrite = (original, result)
                rewriteError = RewriteTokens.changes(from: original, to: result)
            } catch {
                changedRewrite = nil
                rewriteError = "\(error)"
            }
        }
    }

    func undoRewrite() {
        guard let previous = textBeforeRewrite else { return }
        draftText = previous
        textBeforeRewrite = nil
    }

    private func updateRewriteError() {
        guard rewriteError != nil else { return }
        rewriteError = changedRewrite.flatMap { draftText.isEmpty ? nil : RewriteTokens.changes(from: $0.draft, to: $0.rewrite, in: draftText) }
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

    private func finish(_ service: Service, _ state: OutcomeState) {
        guard session.finish(service, state) else { return saveDraft() }
        draftText = ""
        draftImageURL = ""
        draftAttachment = nil
        textBeforeRewrite = nil
    }
}
