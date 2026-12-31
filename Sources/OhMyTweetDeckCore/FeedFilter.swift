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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClefSettings()
        self.init(enabled: (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled,
                  baseURL: (try? c.decode(String.self, forKey: .baseURL)) ?? d.baseURL,
                  avoid: (try? c.decode(String.self, forKey: .avoid)) ?? d.avoid,
                  want: (try? c.decode(String.self, forKey: .want)) ?? d.want,
                  threshold: (try? c.decode(Double.self, forKey: .threshold)) ?? d.threshold)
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FilterRules()
        func list(_ key: CodingKeys) -> [String]? { (try? c.decode(Readable<String>.self, forKey: key))?.elements }
        self.init(enabled: (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled,
                  allowedHandles: list(.allowedHandles) ?? d.allowedHandles,
                  blockedHandles: list(.blockedHandles) ?? d.blockedHandles,
                  handlePatterns: list(.handlePatterns) ?? d.handlePatterns,
                  keywords: list(.keywords) ?? d.keywords,
                  hookPhrases: list(.hookPhrases) ?? d.hookPhrases,
                  clef: (try? c.decode(ClefSettings.self, forKey: .clef)) ?? d.clef)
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
        if let p = firstMatch(rules.handlePatterns, in: post.handle) {
            return .hide(reason: "handle contains \"\(p)\"")
        }
        if let k = firstMatch(rules.keywords, in: post.text) {
            return .hide(reason: "keyword \"\(k)\"")
        }
        if let h = firstMatch(rules.hookPhrases, in: post.text) {
            return .hide(reason: "hook phrase \"\(h)\"")
        }
        return rules.clef.enabled ? .needsModel : .show
    }

    /// Languages that pair other letters than Unicode does, and the letters concerned.
    private static let ownPairs: [(language: Locale, letters: Set<Character>)] = [
        (Locale(identifier: "tr"), ["i", "ı", "I", "İ"]),
        (Locale(identifier: "lt"), ["Ì", "Í", "Ĩ", "i̇̀", "i̇́", "i̇̃"]),
    ]

    private static func firstMatch(_ entries: [String], in text: String) -> String? {
        let foldedText = caseFolded(text)
        lazy var greekText = text.contains(where: GreekLetter.isGreek) ? GreekLetter.letters(text) : []
        return entries.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { entry in
            guard !entry.isEmpty else { return false }
            return foldedText.contains(caseFolded(entry))
                || ownPairs.contains { language, letters in
                    entry.contains(where: letters.contains)
                        && text.lowercased(with: language).contains(entry.lowercased(with: language))
                }
                || entry.contains(where: GreekLetter.isGreek) && GreekLetter.find(entry, in: greekText)
        }?.lowercased()
    }

    /// Small letters by way of the capitals, so `ς` meets `σ` and `ß` meets `SS`. The capital of `ı` is `I`,
    /// which would make it an `i`; the Armenian `և` is `ԵՎ` in capitals but `ԵՒ` in Unicode's tables.
    fileprivate static func caseFolded(_ s: String) -> String {
        let folded = s.split(separator: "ı", omittingEmptySubsequences: false)
            .map { $0.lowercased().uppercased().lowercased() }.joined(separator: "ı")
        return folded.unicodeScalars.contains("ւ") ? folded.replacingOccurrences(of: "եւ", with: "եվ") : folded
    }
}

/// Greek words in capitals carry no accent (`κέρδος`, `ΚΕΡΔΟΣ`), while in small letters it tells
/// words apart (`ποτέ`, `πότε`).
private struct GreekLetter {
    let folded: String, bare: String, isBareCapital: Bool

    static func isGreek(_ letter: Character) -> Bool {
        letter.unicodeScalars.first.map { (0x370...0x3FF).contains($0.value) || (0x1F00...0x1FFF).contains($0.value) } ?? false
    }

    static func letters(_ s: String) -> [GreekLetter] {
        s.flatMap { letter in
            guard isGreek(letter) else {
                let small = letter.lowercased()
                return [GreekLetter(folded: small, bare: small, isBareCapital: false)]
            }
            let written = String(letter)
            let isBareCapital = letter.isUppercase && written.uppercased(with: Locale(identifier: "el")) == written
            return RuleEngine.caseFolded(written).map {
                let folded = String($0)
                return GreekLetter(folded: folded, bare: folded.folding(options: .diacriticInsensitive, locale: nil), isBareCapital: isBareCapital)
            }
        }
    }

    func spells(_ other: GreekLetter) -> Bool {
        folded == other.folded || bare == other.bare && (isBareCapital || other.isBareCapital)
    }

    static func find(_ entry: String, in text: [GreekLetter]) -> Bool {
        guard !text.isEmpty else { return false }
        let entry = letters(entry)
        return text.indices.dropLast(entry.count - 1).contains { start in
            zip(text[start...], entry).allSatisfy { $0.spells($1) }
        }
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
        (try? Data(contentsOf: fileURL)).map(Self.read) ?? FilterRules()
    }

    public func save(_ rules: FilterRules) throws {
        try SavedFile.save(rules, to: fileURL, read: Self.read)
    }

    static func read(_ data: Data) -> FilterRules {
        let isWhole = (try? JSONSerialization.jsonObject(with: data)) != nil
        var json = SavedFile.json(data) as? [String: Any] ?? [:]
        json.merge(FilterLines(data).json) { read, line in
            if let read = read as? [String: Any], let line = line as? [String: Any] {
                return read.merging(line) { isWhole ? $0 : $1 }
            }
            return isWhole ? read : line
        }
        return SavedFile.decode(FilterRules.self, from: json) ?? FilterRules()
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
