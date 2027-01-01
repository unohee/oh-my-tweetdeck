import Foundation

/// The image address a person typed or pasted, read the way a browser reads its address bar.
public enum ImageAddress: Equatable, Sendable {
    case none
    case url(URL)
    case unreadable

    public init(typed: String) {
        let text = Self.unwrapped(typed)
        guard !text.isEmpty else { self = .none; return }
        self = Self.parse(text).map(ImageAddress.url) ?? .unreadable
    }

    private static let wrappers: [Character: Character] = [
        "\"": "\"", "'": "'", "`": "`", "<": ">", "(": ")", "[": "]",
        "\u{201C}": "\u{201D}", "\u{2018}": "\u{2019}", "\u{201E}": "\u{201C}", "\u{AB}": "\u{BB}",
        "\u{300C}": "\u{300D}", "\u{300E}": "\u{300F}", "\u{3008}": "\u{3009}", "\u{300A}": "\u{300B}",
    ]

    private static let blanks = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    private static func unwrapped(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: blanks)
        while text.count > 1, let first = text.first, let closing = wrappers[first], text.last == closing {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: blanks)
        }
        return text
    }

    private static func parse(_ text: String) -> URL? {
        // Two addresses pasted together have no single meaning.
        let starts = text.split(whereSeparator: \.isWhitespace).filter { $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }
        guard starts.count < 2 else { return nil }
        // https://url.spec.whatwg.org/#concept-basic-url-parser: "Remove all ASCII tab or newline from input."
        let line = String(String.UnicodeScalarView(text.unicodeScalars.filter { !["\t", "\n", "\r"].contains($0) }))
        guard let separator = line.range(of: "://") else { return URL(string: line) }
        let rest = line[separator.upperBound...]
        let end = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
        // The host is parsed on its own, because Foundation escapes a whole address again, `%20`
        // included, as soon as one character of it needs escaping.
        guard let site = URL(string: String(line[..<separator.upperBound]) + rest[..<end]) else { return nil }
        if ["http", "https"].contains(site.scheme?.lowercased()), (site.host ?? "").isEmpty { return nil }
        return URL(string: site.absoluteString + escaped(rest[end...]))
    }

    private static func escaped(_ part: Substring) -> String {
        part.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .map { Service.encoded(String($0), allowing: Service.queryBytes) }.joined(separator: "#")
    }
}
