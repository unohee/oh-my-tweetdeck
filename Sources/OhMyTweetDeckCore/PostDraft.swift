import Foundation

/// What the user wants to send, before it is fanned out to each service.
public struct PostDraft: Equatable, Sendable {
    public var text: String
    /// Publicly reachable image URL. Instagram and Threads' Graph APIs fetch the image
    /// themselves, so a local file cannot be sent directly.
    public var imageURL: URL?
    /// Local image file. X gets the file itself; Threads and Instagram get it through the
    /// user's object storage (uploaded just before posting, then `imageURL` is set).
    public var attachment: URL?
    /// An image address was typed that names no address, so the post would go out without it.
    public var hasUnreadableImageAddress = false
    public var targets: Set<Service>

    /// The draft as the composer shows it: an attached file takes the place of the address field.
    public init(text: String, typedImageAddress: String, attachment: URL?, targets: Set<Service>) {
        let address = attachment == nil ? ImageAddress(typed: typedImageAddress) : .none
        self.init(text: text, attachment: attachment, targets: targets)
        switch address {
        case .none: break
        case .url(let url): imageURL = url
        case .unreadable: hasUnreadableImageAddress = true
        }
    }

    public init(text: String, imageURL: URL? = nil, attachment: URL? = nil, targets: Set<Service>) {
        self.text = text
        self.imageURL = imageURL
        self.attachment = attachment
        self.targets = targets
    }

    /// True when the draft carries an image in either form.
    public var hasImage: Bool { imageURL != nil || attachment != nil }
}

/// Why a draft cannot go to a given service. Checked before any network call.
public enum DraftProblem: Equatable, Sendable, CustomStringConvertible {
    case empty
    case tooLong(over: Int)
    case tooManyHashtags(Int, limit: Int)
    case tooManyMentions(Int, limit: Int)
    case tooManyLinks(Int, limit: Int)
    case imageRequired
    case imageMustBeHTTPS
    case imageAddressUnreadable
    case imageHostPrivate
    case imageStorageMissing
    case imageStoragePrivate
    case notPostable

    public var description: String {
        switch self {
        case .empty: return "Nothing to post"
        case .tooLong(let over): return "\(over) over the limit"
        case .tooManyHashtags(let count, let limit): return "\(count) hashtags, at most \(limit)"
        case .tooManyMentions(let count, let limit): return "\(count) @ tags, at most \(limit)"
        case .tooManyLinks(let count, let limit): return "\(count) different links, at most \(limit)"
        case .imageRequired: return "Needs a public image URL"
        case .imageMustBeHTTPS: return "Image URL must be https"
        case .imageAddressUnreadable: return "Cannot read the image URL"
        case .imageHostPrivate: return "Image URL is on a private network, it must be public"
        case .imageStorageMissing: return "Set up image storage in Accounts to send a file here"
        case .imageStoragePrivate: return "Image storage has a public URL on a private network, change it in Accounts"
        case .notPostable: return "Watch-only service"
        }
    }
}

public enum DraftValidator {
    /// Problems that block posting `draft` to `service`. Empty means OK.
    /// `canUpload`: object storage is configured, so a local attachment can become a public URL.
    /// `uploadHost`: the host of that URL, when it is known.
    public static func problems(_ draft: PostDraft, for service: Service, canUpload: Bool = true,
                                uploadHost: String? = nil) -> [DraftProblem] {
        guard service.isPostTarget else { return [.notPostable] }
        var problems: [DraftProblem] = []
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let remaining = TextMetrics.remaining(draft.text, for: service)
        if remaining < 0 { problems.append(.tooLong(over: -remaining)) }

        problems += tokenProblems(draft.text, for: service)

        if let url = draft.imageURL {
            if url.scheme?.lowercased() != "https" {
                problems.append(.imageMustBeHTTPS)
            } else if service != .x, let host = url.host, PrivateHost.contains(host) {
                problems.append(.imageHostPrivate)
            }
        }
        if draft.hasUnreadableImageAddress { problems.append(.imageAddressUnreadable) }
        // Graph API services need a URL; a file alone only works if it can be uploaded.
        let needsUpload = service != .x && draft.imageURL == nil && draft.attachment != nil
        if needsUpload && !canUpload { problems.append(.imageStorageMissing) }
        if needsUpload, canUpload, let uploadHost, PrivateHost.contains(uploadHost) { problems.append(.imageStoragePrivate) }
        switch service {
        case .instagram:
            if !draft.hasImage && !draft.hasUnreadableImageAddress { problems.append(.imageRequired) }
        case .x:
            if trimmed.isEmpty && draft.attachment == nil { problems.append(.empty) }
        case .threads:
            if trimmed.isEmpty && !draft.hasImage { problems.append(.empty) }
        case .youtube:
            break  // unreachable: rejected above
        }
        return problems
    }

    /// Limits Meta documents beside the length, read 2027-01-01. Instagram: "30 hashtags, and 20 @ tags",
    /// https://developers.facebook.com/documentation/instagram-platform/instagram-graph-api/reference/ig-user/media
    /// Threads: "more than 5 links fail to post", https://developers.facebook.com/documentation/threads/posts
    private static func tokenProblems(_ text: String, for service: Service) -> [DraftProblem] {
        switch service {
        case .instagram:
            let hashtags = PostTokens.hashtagCount(in: text), mentions = PostTokens.mentionCount(in: text)
            return (hashtags > 30 ? [.tooManyHashtags(hashtags, limit: 30)] : [])
                + (mentions > 20 ? [.tooManyMentions(mentions, limit: 20)] : [])
        case .threads:
            let links = PostTokens.uniqueLinks(in: text).count
            return links > 5 ? [.tooManyLinks(links, limit: 5)] : []
        case .x, .youtube:
            return []
        }
    }

    /// Non-blocking caveats shown next to a target, e.g. parts of the draft it will drop.
    public static func notes(_ draft: PostDraft, for service: Service) -> [String] {
        // X attaches local files only; a URL-only image is not fetched there.
        if service == .x && draft.imageURL != nil && draft.attachment == nil {
            return ["Text only — X takes an image as a file, not as a URL"]
        }
        return []
    }
}
