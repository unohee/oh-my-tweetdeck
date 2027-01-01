import Foundation

enum RewriteAnswer {
    static func post(in answer: String, draft: String) -> String {
        let draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return unquoted(withoutReasoning(answer, draft: draft), draft: draft)
    }

    // The formats that vLLM, Ollama and Open WebUI take apart (read 2027-01-01).
    private static var marker: Regex<(Substring, reasoning: Substring?, reasoningEnd: Substring?, answer: Substring?, answerEnd: Substring?)> {
        #/
        (?=[<◁\[] | to= | Here | \Athought) (?: (?<reasoning>
            <(?:[a-z]+[:|])?(?:think(?:ing)?|thought|reason(?:ing)?)(?:[:_][^\s<>]*)?(?:\s+[a-z]+=[^<>]*)?> | ◁think▷ | \[THINK\]
            | <\|(?:START_THINKING|begin_of_thought|content_thinking|plamo:begin_think:plamo)\|>
            | <\|channel\|>analysis<\|message\|> | <\|channel>(?:thought\b)? | <\|open\|>\s*think\s*<\|sep\|> | to=self<\|message\|>
            | Here(?:\ is|['’]s)\ my\ thought\ process: )
        | (?<reasoningEnd>
            </(?:[a-z]+[:|])?(?:think(?:ing)?|thought|reason(?:ing)?)(?:[:_][^\s<>]*)?> | ◁/think▷ | \[/THINK\]
            | <\|(?:END_THINKING|end_of_thought|plamo:end_think:plamo)\|> | <channel\|> | <\|close\|>\s*think\s*<\|sep\|> )
        | (?<answer>
            <(?:response|answer)> | <\|(?:START_RESPONSE|START_TEXT|begin_of_solution|content_text)\|>
            | <\|channel\|>(?:final|commentary)<\|message\|> | <\|open\|>\s*response\s*<\|sep\|> | (?:to=(?:user|commentary))?<\|message\|>
            | <｜user｜>\s*(?:<｜name｜>[^<]*</｜name｜>\s*)?<｜content｜> | Here(?:\ is|['’]s)\ my\ response: | \Athought\n )
        | (?<answerEnd>
            </(?:response|answer)> | <\|(?:END_RESPONSE|END_TEXT|END_OF_TURN_TOKEN|end_of_solution|content_model_end_sampling)\|>
            | <\|(?:end|return|eom|eot|im_end|end_message|endoftext)\|> | <turn\|> | <\|close\|>\s*(?:response|message)\s*<\|sep\|>
            | </｜(?:content|user)｜> | <｜return｜> | <\|start\|>assistant | <\|message_model\|> ) )
        /#.ignoresCase()
    }

    private enum Role { case reasoning, reasoningEnd, answer, answerEnd }
    private struct Marker {
        let range: Range<String.Index>, role: Role, spelling: String
    }

    private static func markers(_ text: String, draft: String) -> [Marker] {
        text.matches(of: marker).compactMap { match in
            let found = match.output, spelling = found.0.lowercased()
            let isPhraseOfTheDraft = spelling.hasPrefix("here") && draft.localizedCaseInsensitiveContains(spelling.hasSuffix("process:") ? "my thought process" : "my response")
            if isPhraseOfTheDraft { return nil }
            let role: Role = found.reasoning != nil ? .reasoning : found.reasoningEnd != nil ? .reasoningEnd : found.answer != nil ? .answer : .answerEnd
            return Marker(range: match.range, role: role, spelling: spelling)
        }
    }

    private static func withoutReasoning(_ answer: String, draft: String) -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines), found = markers(text, draft: draft)
        let post = partWithTheMarkers(of: draft, in: text, found) ?? {
            var kept = "", beforeReasoning = "", start = text.startIndex, place = Role.answer
            for marker in found {
                switch marker.role {
                case .reasoning:
                    if place == .answer { kept += text[start..<marker.range.lowerBound] }
                    place = .reasoning
                case .reasoningEnd, .answer:
                    if place == .reasoning, marker.role == .answer { beforeReasoning = kept }
                    if place != .reasoning || marker.role == .answer { kept = "" }
                    place = .answer
                    start = marker.range.upperBound
                case .answerEnd where place == .answer:
                    kept += text[start..<marker.range.lowerBound]
                    place = .answerEnd
                case .answerEnd: break
                }
            }
            if place == .answer { kept += text[start...] }
            return kept.allSatisfy(\.isWhitespace) ? beforeReasoning : kept
        }()
        return post.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func partWithTheMarkers(of draft: String, in text: String, _ found: [Marker]) -> String? {
        let own = markers(draft, draft: draft), spellings = own.map(\.spelling)
        guard !own.isEmpty, found.count >= own.count else { return nil }
        for first in (0...(found.count - own.count)).reversed() {
            let next = first + own.count
            guard found[first..<next].map(\.spelling) == spellings, first == 0 || found[first - 1].role != .reasoning,
                  next == found.count || found[next].role == .answerEnd else { continue }
            let start = first == 0 ? text.startIndex : found[first - 1].range.upperBound
            let end = next == found.count ? text.endIndex : found[next].range.lowerBound
            let marker = found[first], opens = marker.role == .reasoning || marker.role == .answer
            if opens, own[0].range.lowerBound > draft.startIndex, text[start..<marker.range.lowerBound].allSatisfy(\.isWhitespace) {
                let close = found[first...].first { $0.role == .reasoningEnd || $0.role == .answerEnd }?.range.upperBound ?? text.endIndex
                guard draft.contains(text[marker.range.lowerBound..<close]) else { return nil }
            }
            return String(text[start..<end])
        }
        return nil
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
