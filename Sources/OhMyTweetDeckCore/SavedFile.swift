import Foundation

/// Reads and writes the deck's JSON files (`columns.json`, `filters.json`) without losing what this
/// build cannot read: a hand edit, a torn write, or a field a newer version added.
enum SavedFile {
    /// The JSON in `data`; from a damaged file, every value that is still readable.
    static func json(_ data: Data) -> Any? {
        if let whole = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) { return finite(whole) }
        var parser = LenientJSON(data)
        return parser.parse().flatMap(finite)
    }

    /// `json` without numbers too large for a Double: JSONSerialization reads `1e999` as infinity
    /// but raises an Objective-C exception, which Swift cannot catch, when asked to write it.
    private static func finite(_ json: Any) -> Any? {
        switch json {
        case let number as NSNumber: return number.doubleValue.isFinite ? number : nil
        case let array as [Any]: return array.compactMap(finite)
        case let object as [String: Any]: return object.compactMapValues(finite)
        default: return json
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: Any) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Every `T` in a file that is not a plain list of them. Intact objects are found wherever they
    /// start, so damage before one, such as a lost quote, does not swallow it.
    static func salvage<T: Decodable>(_ type: T.Type, from data: Data) -> [T] {
        let bytes = Array(data)
        var found: [T] = []
        var gap = 0
        func readGap(to end: Int) {
            var parser = LenientJSON(Data(bytes[gap..<end]))
            while let json = parser.parse().flatMap(finite) {
                found += (json as? [Any] ?? [json]).compactMap { decode(type, from: $0) }
            }
        }
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "{"), let end = LenientJSON.endOfObject(in: bytes, at: i),
               let whole = try? JSONDecoder().decode(type, from: Data(bytes[i..<end])) {
                readGap(to: i)
                found.append(whole)
                i = end
                gap = end
            } else {
                i += 1
            }
        }
        readGap(to: bytes.count)
        return found
    }

    /// Replaces `file` with `value`. When reading the file with `read` does not account for
    /// everything in it, a copy stays beside it; if that copy cannot be made, nothing is written.
    static func save<T: Encodable>(_ value: T, to file: URL, read: (Data) -> T) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(value)
        if FileManager.default.fileExists(atPath: file.path) {
            if let old = try? Data(contentsOf: file) {
                if !covers(old, try encoder.encode(read(old))) { try keep(old, of: file) }
            } else {
                try FileManager.default.moveItem(at: file, to: try freeName(for: file))
            }
        }
        // Atomic, so a crash mid-save cannot leave a truncated file.
        try encoded.write(to: file, options: .atomic)
    }

    /// Whether everything in the JSON `original` is also in `copy`.
    private static func covers(_ original: Data, _ copy: Data) -> Bool {
        guard let a = try? JSONSerialization.jsonObject(with: original, options: .fragmentsAllowed),
              let b = try? JSONSerialization.jsonObject(with: copy, options: .fragmentsAllowed) else { return false }
        return covers(a, b)
    }

    private static func covers(_ original: Any, _ copy: Any) -> Bool {
        switch (original, copy) {
        case let (a as [String: Any], b as [String: Any]):
            return a.allSatisfy { key, value in b[key].map { covers(value, $0) } ?? false }
        case let (a as [Any], b as [Any]):
            return a.count == b.count && zip(a, b).allSatisfy { covers($0, $1) }
        case let (a as NSNumber, b as NSNumber):
            return a.doubleValue.isFinite && abs(a.doubleValue - b.doubleValue) <= abs(a.doubleValue) * 1e-12
        case let (a as String, b as String):
            return a == b
        default:
            return false
        }
    }

    private static func keep(_ data: Data, of file: URL) throws {
        for number in 1... {
            let copy = name(number, for: file)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                return try data.write(to: copy, options: .withoutOverwriting)
            }
            if (try? Data(contentsOf: copy)) == data { return }
        }
    }

    private static func freeName(for file: URL) throws -> URL {
        (1...).lazy.map { name($0, for: file) }.first { !FileManager.default.fileExists(atPath: $0.path) }!
    }

    /// `columns.original-1.json` beside `columns.json`.
    private static func name(_ number: Int, for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("original-\(number)").appendingPathExtension(file.pathExtension)
    }
}

/// An array that drops the elements it cannot decode.
struct Readable<Element: Decodable>: Decodable {
    var elements: [Element]

    private struct Slot: Decodable {
        let element: Element?
        init(from decoder: Decoder) throws { element = try? Element(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        elements = try [Slot](from: decoder).compactMap(\.element)
    }
}

/// Reads damaged JSON: skips what makes no sense up to the next comma or closing bracket, and
/// closes whatever a truncated file left open.
private struct LenientJSON {
    private let bytes: [UInt8]
    private var i = 0
    private static let maxDepth = 64

    init(_ data: Data) { bytes = Array(data) }

    /// The index after the bracket that closes the object at `start`.
    static func endOfObject(in bytes: [UInt8], at start: Int) -> Int? {
        var depth = 0, inString = false, i = start
        while i < min(bytes.count, start + 65_536), depth <= maxDepth {
            switch (bytes[i], inString) {
            case (UInt8(ascii: "\\"), true): i += 1
            case (UInt8(ascii: "\""), _): inString.toggle()
            case (UInt8(ascii: "{"), false): depth += 1
            case (UInt8(ascii: "}"), false):
                depth -= 1
                if depth == 0 { return i + 1 }
            default: break
            }
            i += 1
        }
        return nil
    }

    mutating func parse() -> Any? {
        // Skip a byte order mark or stray text before the next bracket.
        while i < bytes.count, bytes[i] != UInt8(ascii: "["), bytes[i] != UInt8(ascii: "{") { i += 1 }
        return value(depth: 0)
    }

    private mutating func skipSpace() {
        while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
    }

    private mutating func value(depth: Int) -> Any? {
        skipSpace()
        guard i < bytes.count else { return nil }
        guard depth < Self.maxDepth else { i = bytes.count; return nil }
        switch bytes[i] {
        case UInt8(ascii: "["): return array(depth: depth)
        case UInt8(ascii: "{"): return object(depth: depth)
        case UInt8(ascii: "\""): return string()
        default: return scalar()
        }
    }

    private mutating func array(depth: Int) -> [Any] {
        var elements: [Any] = []
        i += 1
        while nextItem(until: UInt8(ascii: "]")) {
            if let element = value(depth: depth + 1) { elements.append(element) }
        }
        return elements
    }

    private mutating func object(depth: Int) -> [String: Any] {
        var members: [String: Any] = [:]
        i += 1
        while nextItem(until: UInt8(ascii: "}")) {
            guard bytes[i] == UInt8(ascii: "\""), let key = string() else { skipToken(); continue }
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { continue }
            i += 1
            if let member = value(depth: depth + 1) { members[key] = member }
        }
        return members
    }

    /// Moves to the next item of a container, or past its end.
    private mutating func nextItem(until close: UInt8) -> Bool {
        while i < bytes.count {
            skipSpace()
            guard i < bytes.count else { return false }
            if bytes[i] == close { i += 1; return false }
            // The other bracket closes a container around this one: its own closing bracket is missing.
            if bytes[i] == UInt8(ascii: "]") || bytes[i] == UInt8(ascii: "}") { return false }
            if bytes[i] != UInt8(ascii: ","), bytes[i] != UInt8(ascii: ":") { return true }
            i += 1
        }
        return false
    }

    private mutating func skipToken() {
        i += 1
        while i < bytes.count, !Self.delimiters.contains(bytes[i]) { i += 1 }
    }

    private static let delimiters = Set(",:[]{}\" \t\r\n".utf8)

    private mutating func string() -> String? {
        let start = i
        i += 1
        // A string never holds a raw line break, so one that reaches it has lost its closing quote.
        while i < bytes.count, bytes[i] != UInt8(ascii: "\""), bytes[i] != UInt8(ascii: "\n") {
            i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1
        }
        guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { i = min(i, bytes.count); return nil }
        i += 1
        return fragment(start..<i) as? String
    }

    private mutating func scalar() -> Any? {
        let start = i
        skipToken()
        return fragment(start..<i)
    }

    private func fragment(_ range: Range<Int>) -> Any? {
        let text = Data(String(decoding: bytes[range], as: UTF8.self).utf8)
        return try? JSONSerialization.jsonObject(with: text, options: .fragmentsAllowed)
    }
}
