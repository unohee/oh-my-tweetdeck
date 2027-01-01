import Foundation

enum RewriteAnswer {
    static func post(in answer: String, draft: String) -> String {
        let draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return unquoted(withoutReasoning(answer, draft: draft), draft: draft)
    }

    // The spellings vLLM's reasoning parsers and mistral-common know (read 2027-01-01), and the channels of gpt-oss.
    private static var opening: Regex<Substring> {
        #/<(?:[a-z]+[:|])?think(?:ing)?(?:[:_][^\s<>]*)?>|\[THINK\]|<\|START_THINKING\|>|<\|channel\|>analysis<\|message\|>/#.ignoresCase()
    }
    private static var closing: Regex<Substring> {
        #/<\/(?:[a-z]+[:|])?think(?:ing)?(?:[:_][^\s<>]*)?>|\[\/THINK\]|<\|END_THINKING\|>|<\|channel\|>final<\|message\|>/#.ignoresCase()
    }

    private struct Tag {
        let range: Range<String.Index>, opens: Bool, spelling: String
    }

    private static func tags(_ text: String) -> [Tag] {
        [(opening, true), (closing, false)].flatMap { pattern, opens in
            text.ranges(of: pattern).map { Tag(range: $0, opens: opens, spelling: text[$0].lowercased()) }
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func withoutReasoning(_ answer: String, draft: String) -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines), found = tags(text)
        let post = endWithTheTags(of: draft, in: text, found) ?? {
            var kept = "", start = text.startIndex, block: Tag?
            for tag in found {
                if tag.opens {
                    if block == nil { kept += text[start..<tag.range.lowerBound] }
                    block = block ?? tag
                } else {
                    if block == nil { kept = "" }
                    block = nil
                    start = tag.range.upperBound
                }
            }
            return block == nil ? kept + text[start...] : kept
        }()
        return post.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func endWithTheTags(of draft: String, in text: String, _ found: [Tag]) -> String? {
        let own = tags(draft), before = found.count - own.count
        guard !own.isEmpty, before >= 0, found[before...].map(\.spelling) == own.map(\.spelling),
              before == 0 || !found[before - 1].opens else { return nil }
        let start = before == 0 ? text.startIndex : found[before - 1].range.upperBound
        let first = found[before]
        if first.opens, own[0].range.lowerBound > draft.startIndex, text[start..<first.range.lowerBound].allSatisfy(\.isWhitespace) {
            let end = found[before...].first { !$0.opens }?.range.upperBound ?? text.endIndex
            guard draft.contains(text[first.range.lowerBound..<end]) else { return nil }
        }
        return String(text[start...])
    }

    private static let pairs: [(open: Character, close: Character)] = [
        ("\"", "\""), ("“", "”"), ("„", "“"), ("„", "”"), ("「", "」"), ("『", "』"), ("«", "»"), ("'", "'"), ("‘", "’"),
    ]

    private static let deepestNesting = 4

    private static func unquoted(_ answer: String, draft: String) -> String {
        var text = answer
        for (inner, pair) in layers(answer).dropLast(layers(draft).count) {
            if draft.contains(text) { break }
            if pair.close == "'" || pair.close == "’", draft.first == pair.open || draft.last == pair.close { break }
            if let quotation = longestQuotation(in: draft), abs(inner.count - quotation) < abs(inner.count - draft.count) { break }
            text = inner
        }
        return text
    }

    private static func layers(_ text: String) -> [(inner: String, pair: (open: Character, close: Character))] {
        var layers: [(inner: String, pair: (open: Character, close: Character))] = []
        while layers.count < deepestNesting, let next = unwrapped(layers.last?.inner ?? text) { layers.append(next) }
        return layers
    }

    private static func unwrapped(_ text: String) -> (inner: String, pair: (open: Character, close: Character))? {
        let letters = Array(text)
        guard letters.count > 1, let pair = pairs.first(where: { letters.first == $0.open && letters.last == $0.close && isOneQuotation(letters, $0) }) else { return nil }
        return (String(letters[1..<(letters.count - 1)]).trimmingCharacters(in: .whitespacesAndNewlines), pair)
    }

    private static func isOneQuotation(_ letters: [Character], _ pair: (open: Character, close: Character)) -> Bool {
        let marks = letters.indices.dropFirst().dropLast().filter {
            (letters[$0] == pair.open || letters[$0] == pair.close) && !isApostrophe(letters, $0)
        }
        if pair.open != pair.close {
            var depth = 1
            for mark in marks {
                depth += letters[mark] == pair.open ? 1 : -1
                if depth == 0 { return false }
            }
            return true
        }
        guard let first = marks.first else { return true }
        let isInchMark = marks.count == 1 && letters[first - 1].isNumber
        if isInchMark { return true }
        let before = letters[first - 1], after = letters[first + 1]
        return !after.isWhitespace && (first == 1 || before.isWhitespace || "([{<“‘「『«—–-/:".contains(before))
    }

    private static func isApostrophe(_ letters: [Character], _ i: Int) -> Bool {
        (letters[i] == "'" || letters[i] == "’") && letters[i - 1].isCased && letters[i + 1].isCased
    }

    private static func longestQuotation(in draft: String) -> Int? {
        let letters = Array(draft)
        return pairs.compactMap { pair -> Int? in
            var start: Int?, longest: Int?
            for i in letters.indices where !(i > 0 && i < letters.count - 1 && isApostrophe(letters, i)) {
                if let from = start, letters[i] == pair.close {
                    longest = max(longest ?? 0, i - from - 1)
                    start = nil
                } else if letters[i] == pair.open { start = i }
            }
            return longest
        }.max()
    }
}
