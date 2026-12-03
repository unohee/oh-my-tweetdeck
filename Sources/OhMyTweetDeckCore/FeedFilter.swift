import Foundation

/// One post read from a feed page.
public struct FeedPost: Codable, Hashable, Sendable {
    /// Stable id from the page (Threads: the `/post/<code>` shortcode). Empty when unknown.
    public var id: String
    /// Author handle without the leading `@`.
    public var handle: String
    public var text: String

    public init(id: String, handle: String, text: String) {
        self.id = id
        self.handle = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
        self.text = text
    }

    /// Cache key: the page id when present, otherwise handle + text.
    public var cacheKey: String {
        id.isEmpty ? "\(handle.lowercased())|\(text.hashValue)" : id
    }
}

/// What the deck does with a post.
public enum FeedVerdict: Equatable, Sendable {
    case show
    case hide(reason: String)
    /// Rules did not decide; ask the model (only when the model stage is enabled).
    case needsModel

    public var isHidden: Bool { if case .hide = self { return true } else { return false } }
}

/// Settings of the local Clef decision model stage.
public struct ClefSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var baseURL: String
    /// Natural-language description of posts the reader does not want to see.
    public var avoid: String
    /// Optional description of posts the reader wants; a strong match overrides `avoid`.
    public var want: String
    /// Hide when P(avoid) reaches this value.
    public var threshold: Double

    public static let defaultAvoid =
        "AI tool promotion, income or growth bragging, engagement bait, or hook-only posts that tease without saying anything (e.g. \"save this\", \"nobody tells you this\", \"comment X and I'll DM you\")."

    public init(enabled: Bool = false, baseURL: String = "http://127.0.0.1:8765",
                avoid: String = ClefSettings.defaultAvoid, want: String = "", threshold: Double = 0.75) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.avoid = avoid
        self.want = want
        self.threshold = threshold
    }
}

/// The reader's feed filter. Lists are matched case-insensitively.
public struct FilterRules: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Always shown, before any other rule.
    public var allowedHandles: [String]
    /// Hidden by exact handle (the stub's "hide this account").
    public var blockedHandles: [String]
    /// Hidden when the handle contains one of these (e.g. `.ai`).
    public var handlePatterns: [String]
    /// Hidden when the text contains one of these.
    public var keywords: [String]
    /// Hook phrases typical of engagement bait; hidden when the text contains one.
    public var hookPhrases: [String]
    public var clef: ClefSettings

    public static let defaultHookPhrases = [
        "저장해두세요", "저장해 두세요", "아무도 안 알려주는", "아무도 알려주지 않는", "댓글 남기면", "댓글 달면",
        "댓글로 알려", "DM 드릴게요", "디엠 드릴게요", "모르면 손해", "이거 하나로", "월 1000", "월천",
        "comment below and", "nobody talks about", "save this post",
    ]

    public init(enabled: Bool = true, allowedHandles: [String] = [], blockedHandles: [String] = [],
                handlePatterns: [String] = [".ai"], keywords: [String] = [],
                hookPhrases: [String] = FilterRules.defaultHookPhrases, clef: ClefSettings = ClefSettings()) {
        self.enabled = enabled
        self.allowedHandles = allowedHandles
        self.blockedHandles = blockedHandles
        self.handlePatterns = handlePatterns
        self.keywords = keywords
        self.hookPhrases = hookPhrases
        self.clef = clef
    }

    // Decode field by field so a file written by an older build still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FilterRules()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        allowedHandles = try c.decodeIfPresent([String].self, forKey: .allowedHandles) ?? d.allowedHandles
        blockedHandles = try c.decodeIfPresent([String].self, forKey: .blockedHandles) ?? d.blockedHandles
        handlePatterns = try c.decodeIfPresent([String].self, forKey: .handlePatterns) ?? d.handlePatterns
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? d.keywords
        hookPhrases = try c.decodeIfPresent([String].self, forKey: .hookPhrases) ?? d.hookPhrases
        clef = try c.decodeIfPresent(ClefSettings.self, forKey: .clef) ?? d.clef
    }

    /// Adds `handle` to the block list (and drops it from the allow list).
    public mutating func block(_ handle: String) {
        let h = Self.normalize(handle)
        guard !h.isEmpty else { return }
        allowedHandles.removeAll { Self.normalize($0) == h }
        if !blockedHandles.contains(where: { Self.normalize($0) == h }) { blockedHandles.append(h) }
    }

    static func normalize(_ handle: String) -> String {
        var h = handle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("@") { h.removeFirst() }
        return h
    }
}

/// Applies `FilterRules` to a post. Pure and synchronous.
public enum RuleEngine {
    public static func evaluate(_ post: FeedPost, rules: FilterRules) -> FeedVerdict {
        guard rules.enabled else { return .show }
        let handle = FilterRules.normalize(post.handle)
        if rules.allowedHandles.contains(where: { FilterRules.normalize($0) == handle }) { return .show }
        if rules.blockedHandles.contains(where: { FilterRules.normalize($0) == handle }) {
            return .hide(reason: "blocked account")
        }
        if let p = firstMatch(rules.handlePatterns.map { $0.lowercased() }, in: handle) {
            return .hide(reason: "handle contains \"\(p)\"")
        }
        let text = post.text.lowercased()
        if let k = firstMatch(rules.keywords.map { $0.lowercased() }, in: text) {
            return .hide(reason: "keyword \"\(k)\"")
        }
        if let h = firstMatch(rules.hookPhrases.map { $0.lowercased() }, in: text) {
            return .hide(reason: "hook phrase \"\(h)\"")
        }
        return rules.clef.enabled ? .needsModel : .show
    }

    private static func firstMatch(_ needles: [String], in haystack: String) -> String? {
        needles.first { needle in
            let n = needle.trimmingCharacters(in: .whitespaces)
            return !n.isEmpty && haystack.contains(n)
        }?.trimmingCharacters(in: .whitespaces)
    }
}

/// Persists `FilterRules` as JSON next to the column layout. Reads never throw.
public struct FilterRuleStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<bundle id>/filters.json`.
    public static func standard(bundleID: String) -> FilterRuleStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FilterRuleStore(fileURL: base.appendingPathComponent(bundleID).appendingPathComponent("filters.json"))
    }

    public func load() -> FilterRules {
        guard let data = try? Data(contentsOf: fileURL),
              let rules = try? JSONDecoder().decode(FilterRules.self, from: data)
        else { return FilterRules() }
        return rules
    }

    public func save(_ rules: FilterRules) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rules).write(to: fileURL, options: .atomic)
    }
}

/// Bounded verdict cache so recycled or re-rendered posts are not judged twice.
public struct VerdictCache: Sendable {
    private var values: [String: FeedVerdict] = [:]
    private var order: [String] = []
    public let capacity: Int

    public init(capacity: Int = 2000) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { values.count }

    public func get(_ key: String) -> FeedVerdict? { values[key] }

    public mutating func set(_ key: String, _ verdict: FeedVerdict) {
        if values.updateValue(verdict, forKey: key) == nil { order.append(key) }
        // Evict oldest-inserted entries; amortise the array shift.
        if order.count > capacity {
            let drop = order.count - capacity
            for k in order.prefix(drop) { values.removeValue(forKey: k) }
            order.removeFirst(drop)
        }
    }

    public mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }
}
