import Foundation

/// One deck column: a service page rendered in its own web view.
public struct Column: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var service: Service
    public var feed: Feed
    /// Stored width in points. Kept for saved decks; the deck now shares the window
    /// width equally (see `DeckLayout`).
    public var width: Double

    public static let widthRange: ClosedRange<Double> = 300...700
    public static let defaultWidth: Double = 380

    public init(id: UUID = UUID(), service: Service, feed: Feed, width: Double = Column.defaultWidth) {
        self.id = id
        self.service = service
        self.feed = feed
        self.width = min(max(width, Column.widthRange.lowerBound), Column.widthRange.upperBound)
    }

    /// Only a column without a readable service or path is given up.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? c.decode(UUID.self, forKey: .id)) ?? UUID(),
                  service: try c.decode(Service.self, forKey: .service),
                  feed: try c.decode(Feed.self, forKey: .feed),
                  width: (try? c.decode(Double.self, forKey: .width)) ?? Column.defaultWidth)
    }

    /// Absolute URL the column loads.
    public var url: URL { service.page(for: feed.path) }

    /// The deck a first launch starts with: home of every service side by side.
    public static var defaultDeck: [Column] {
        Service.postTargets.map { Column(service: $0, feed: $0.feedPresets[0]) }
    }
}

/// Persists the column layout as JSON. Reads never throw: a damaged file yields the columns that
/// can still be read, and a file without any yields the default deck, so the app always starts.
public struct ColumnStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<bundle id>/columns.json`.
    public static func standard(bundleID: String) -> ColumnStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ColumnStore(fileURL: base.appendingPathComponent(bundleID).appendingPathComponent("columns.json"))
    }

    public func load() -> [Column] {
        let columns = (try? Data(contentsOf: fileURL)).map(Self.read) ?? []
        return columns.isEmpty ? Column.defaultDeck : columns
    }

    public func save(_ columns: [Column]) throws {
        try SavedFile.save(columns, to: fileURL, read: Self.read)
    }

    static func read(_ data: Data) -> [Column] {
        let list = try? JSONDecoder().decode(Readable<Column>.self, from: data)
        var seen: Set<UUID> = []
        return (list?.elements ?? SavedFile.salvage(Column.self, from: data)).map { column in
            // Web views and headers are kept by id, so two columns may not share one.
            var column = column
            if !seen.insert(column.id).inserted { column.id = UUID() }
            return column
        }
    }
}

/// How the deck splits the window between its columns.
public enum DeckLayout {
    /// Narrowest a column gets before the deck scrolls sideways instead of shrinking it.
    public static let minColumnWidth: Double = 300

    /// Columns share `available` equally; below `minColumnWidth` each they keep that width
    /// and the deck scrolls.
    public static func columnWidth(available: Double, count: Int, spacing: Double = 1,
                                   minWidth: Double = minColumnWidth) -> Double {
        guard count > 0 else { return minWidth }
        let share = (available - spacing * Double(count - 1)) / Double(count)
        return max(minWidth, share.rounded(.down))
    }
}
