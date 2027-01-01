import Foundation

/// The composer's draft as it is brought back after the app went away.
public struct SavedDraft: Equatable, Sendable {
    public var text: String
    public var imageAddress: String
    public var attachment: URL?
    public var session: CrossPostSession

    public init(text: String = "", imageAddress: String = "", attachment: URL? = nil, session: CrossPostSession = .init()) {
        self.text = text
        self.imageAddress = imageAddress
        self.attachment = attachment
        self.session = session
    }

    public var isEmpty: Bool { text.isEmpty && imageAddress.isEmpty && attachment == nil }
}

/// Keeps one draft in `draft.json`, with a copy of its picture beside it because the original may
/// be moved or deleted before the app runs again.
public final class DraftStore {
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("draft.json") }
    private var pictures: URL { folder.appendingPathComponent("draft-picture") }
    private var copied: Copy?

    private struct Copy {
        let source: URL
        let stamp: Stamp?
        let original: String
        /// `<folder>/<file name>` inside `pictures`.
        let name: String
    }

    private struct Stamp: Equatable {
        let modified: Date?
        let size: Int?

        init?(_ file: URL) {
            guard let of = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path) else { return nil }
            modified = of[.modificationDate] as? Date
            size = of[.size] as? Int
        }
    }

    public init(folder: URL) {
        self.folder = folder
    }

    /// Nil without a draft. A damaged file gives what can still be read, and leaves every service
    /// off when it no longer says which of them have the post.
    public func load() -> SavedDraft? {
        defer { removeUnusedPictures() }
        guard let data = try? Data(contentsOf: file), let saved = SavedFile.json(data) as? [String: Any] else { return nil }
        var draft = SavedDraft(text: saved["text"] as? String ?? "", imageAddress: saved["imageAddress"] as? String ?? "",
                               session: CrossPostSession(targets: []))
        if let picture = saved["picture"] as? [String: Any] {
            let original = picture["original"] as? String ?? ""
            if let name = picture["copy"] as? String, let stamp = Stamp(pictures.appendingPathComponent(name)) {
                let copy = pictures.appendingPathComponent(name)
                copied = Copy(source: copy, stamp: stamp, original: original, name: name)
                draft.attachment = copy
            } else if !original.isEmpty {
                draft.attachment = URL(fileURLWithPath: original)
            }
        }
        if let targets = saved["targets"] as? [Any], let results = saved["results"] as? [String: Any] {
            draft.session = CrossPostSession(
                targets: Set(targets.compactMap { ($0 as? String).flatMap(Self.service) }),
                outcomes: Dictionary(uniqueKeysWithValues: results.compactMap { name, result in
                    Self.service(name).map { ($0, Self.state(of: $0, result)) }
                }))
        }
        return draft.isEmpty ? nil : draft
    }

    /// Writes what is true of the draft if the app goes away now. An empty draft is removed.
    public func save(_ draft: SavedDraft) throws {
        guard !draft.isEmpty else { return try clear() }
        let session = draft.session.ifCutOff()
        var record: [String: Any] = [
            "text": draft.text,
            "imageAddress": draft.imageAddress,
            "targets": session.targets.map(\.rawValue).sorted(),
            "results": Dictionary(uniqueKeysWithValues: session.outcomes.map { ($0.key.rawValue, Self.record($0.value)) }),
        ]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        copied = draft.attachment.flatMap(copy)
        if let copied {
            record["picture"] = ["original": copied.original, "copy": copied.name]
        } else if let attachment = draft.attachment {
            record["picture"] = ["original": attachment.path]
        }
        try write(JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]), to: file)
        removeUnusedPictures()
    }

    /// Forgets the draft. Its picture stays readable for whoever still shows it, until
    /// `removeUnusedPictures`, the next `save` or the next launch.
    public func clear() throws {
        copied = nil
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    public func removeUnusedPictures() {
        let kept = copied?.name.split(separator: "/").first.map(String.init)
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: pictures.path)) ?? [] where entry != kept {
            try? FileManager.default.removeItem(at: pictures.appendingPathComponent(entry))
        }
    }

    /// The copy made before when the picture did not change since, else a new one; nil if the picture
    /// cannot be read.
    private func copy(of source: URL) -> Copy? {
        let stamp = Stamp(source)
        if let copied, copied.source == source, stamp == nil || stamp == copied.stamp { return copied }
        let name = "\(UUID().uuidString)/\(source.lastPathComponent)"
        let target = pictures.appendingPathComponent(name)
        do {
            let data = try Data(contentsOf: source)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(data, to: target)
        } catch { return nil }
        return Copy(source: source, stamp: stamp, original: source.path, name: name)
    }

    private func write(_ data: Data, to target: URL) throws {
        try data.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    private static func service(_ name: String) -> Service? {
        Service(rawValue: name).flatMap { $0.isPostTarget ? $0 : nil }
    }

    private static func record(_ state: CrossPostSession.State) -> [String: String] {
        switch state {
        case .posted(let id): return ["state": "posted"].merging(id.map { ["id": $0] } ?? [:]) { $1 }
        case .failed(let message): return ["state": "failed", "message": message]
        case .unconfirmed(let message): return ["state": "unconfirmed", "message": message]
        case .sending: return ["state": "unconfirmed"]
        }
    }

    /// A result that cannot be read counts as "may be out": the service was sent the post.
    private static func state(of service: Service, _ record: Any) -> CrossPostSession.State {
        let record = record as? [String: Any] ?? [:]
        let message = record["message"] as? String
        switch record["state"] as? String {
        case "posted": return .posted(record["id"] as? String)
        case "failed": return .failed(message ?? "Not sent")
        default: return .unconfirmed(message ?? PublishError.unconfirmed(service).description)
        }
    }
}
