import Foundation

/// Per-service length counting for the composer.
///
/// X is exact (`XTextLength`). The others are close approximations of each service's own rules,
/// chosen to err on the side of over-counting so the composer never green-lights a post the
/// service rejects.
public enum TextMetrics {
    /// Length of `text` in the counting unit of `service`.
    public static func length(of text: String, for service: Service) -> Int {
        switch service {
        case .x: return XTextLength.of(text)
        case .threads: return threadsLength(text)
        case .instagram, .youtube: return text.count
        }
    }

    public static func remaining(_ text: String, for service: Service) -> Int {
        service.maxLength - length(of: text, for: service)
    }

    // MARK: Threads

    /// Threads counts characters, but its docs state emoji count as their UTF-8 byte length.
    static func threadsLength(_ text: String) -> Int {
        text.reduce(0) { sum, character in
            sum + (isEmoji(character) ? String(character).utf8.count : 1)
        }
    }

    // MARK: Helpers

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        // Digits and '#' have Emoji=Yes but are only emoji when followed by VS16 / keycap.
        if first.properties.isEmojiPresentation { return true }
        return first.properties.isEmoji && scalars.count > 1
    }
}
