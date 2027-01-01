import Foundation

enum PostTokens {
    static func hashtagCount(in text: String) -> Int {
        ranges(of: hashtags, in: withoutLinks(text)).reduce(0) { $0 + $1.filter { $0 == "#" }.count }
    }

    static func mentionCount(in text: String) -> Int { ranges(of: mentions, in: withoutLinks(text)).count }

    /// "All unique URLs found in the text field are counted as links":
    /// https://developers.facebook.com/documentation/threads/posts
    static func uniqueLinks(in text: String) -> Set<String> {
        Set(ranges(of: links, in: text).map(trimmed).map(withLowercasedHost))
    }

    enum Kind: String, CaseIterable, CustomStringConvertible {
        case link, mention, hashtag
        var description: String { rawValue }
    }

    /// The distinct links, mentions and hashtags, one list per `Kind`, each as written but without the
    /// punctuation or the particle that is joined to it.
    static func all(in text: String) -> [[String]] {
        let full = text.matches(of: links).map { withoutJoinedWords(text[$0]) }
        var rest = blanking(full.map { $0.startIndex..<$0.endIndex } + text.matches(of: emails), in: text)
        var bare: [Substring] = []
        for start in XTextLength.links(in: rest).map(\.lowerBound) where bare.last.map({ $0.endIndex <= start }) ?? true {
            if let link = bareLink(in: rest[start...]) { bare.append(link) }
        }
        let bareLinks = bare.map(String.init)
        rest = blanking(bare.map { $0.startIndex..<$0.endIndex }, in: rest)
        let tags = rest.matches(of: writtenHashtags).flatMap { run in
            rest[run].split { "#＃".contains($0) }.filter { !$0.allSatisfy { $0.isNumber || $0 == "_" } }
                .map { String(rest[rest.index(before: $0.startIndex)..<$0.endIndex]) }
        }
        return [full.map(String.init) + bareLinks, rest.matches(of: writtenMentions).map { String(rest[$0]) }, tags].map { tokens in
            var seen: Set<String> = []
            return tokens.filter { seen.insert($0).inserted }
        }
    }

    private static let emails = regex(#"(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]*[A-Za-z0-9_%+\-]@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+"#)
    /// A name goes on after a dot only in small letters, so "@jane.Great" is a name and a sentence.
    private static let writtenMentions = regex(#"(?<![A-Za-z0-9_%+\-/@＠])[@＠][A-Za-z0-9_]+(?:\.[a-z0-9_]+)*"#)
    /// An emoji joined to the end of a hashtag is not part of it, one right after the "#" is.
    private static let writtenHashtags = regex(
        #"(?<![A-Za-z0-9_&/])(?:[#＃](?:[\p{L}\p{N}_][\p{L}\p{M}\p{N}_\x{200C}\x{200D}]*|\p{So}[\p{So}\p{Sk}\x{200D}\x{FE0F}]*))+"#)

    private static func blanking(_ ranges: [Range<String.Index>], in text: String) -> String {
        var left = "", from = text.startIndex
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= from {
            left += text[from..<range.lowerBound] + " "
            from = range.upperBound
        }
        return left + text[from...]
    }

    private static func bareLink(in text: Substring) -> Substring? {
        let word = text.prefix { !$0.isWhitespace }
        let absolute = "https://" + word
        guard let match = absolute.matches(of: links).first, match.lowerBound == absolute.startIndex else { return nil }
        let link = word.prefix(withoutJoinedWords(absolute[match]).count - "https://".count)
        let host = link.prefix { !"/?#:".contains($0) }
        // "It is done.Now rest" holds a domain by the letter, and a missing space by sense.
        guard let top = host.split(separator: ".").last, !(top.first!.isUppercase && top.dropFirst().contains(where: \.isLowercase)) else { return nil }
        return link
    }

    /// Ends a link before words of a script without spaces or with particles that are joined to it, as
    /// in "https://e.com/a에서". A path segment that starts in such a script belongs to the link.
    private static func withoutJoinedWords(_ link: Substring) -> Substring {
        let link = trimmed(link)
        let scheme = link.range(of: "://")?.upperBound ?? link.startIndex
        guard var i = link[scheme...].firstIndex(where: { "/?#".contains($0) }) else { return link }
        var previous: Character = "/", segmentIsForeign = false
        while i < link.endIndex {
            let c = link[i], next = link.index(after: i)
            if "/?&#=".contains(c) { segmentIsForeign = false }
            if isForeign(c) {
                guard c.isLetter || c.isNumber, previous != ")", segmentIsForeign || "/=_-+&#:%(".contains(previous) else { return trimmed(link[..<i]) }
                if previous == "/", particles.contains(String(link[i...])) { return link[..<i] }
                segmentIsForeign = true
            } else if c == "(", !segmentIsForeign, !"/=_-".contains(previous), next < link.endIndex, isForeign(link[next]) {
                return trimmed(link[..<i])
            }
            previous = c
            i = next
        }
        // A single syllable, as in "고양이", can be the end of the name itself.
        guard segmentIsForeign, let particle = particles.first(where: { $0.count > 1 && link.hasSuffix($0) }) else { return link }
        let name = link.dropLast(particle.count)
        return name.last.map(isForeign) ?? false ? name : link
    }

    private static let particles: Set<String> = [
        "은", "는", "이", "가", "을", "를", "에", "의", "도", "로", "와", "과", "에서", "으로", "부터", "까지", "에는", "에도", "입니다", "이에요", "예요",
        "は", "が", "を", "に", "で", "へ", "と", "の", "も", "です", "から", "まで", "には", "では",
    ]

    private static func isForeign(_ c: Character) -> Bool {
        !c.isASCII && !(c.isLetter && c.unicodeScalars.first!.value < 0x250)
    }

    private static let hashtags = regex(#"(?<![A-Za-z0-9_&/])(?:#[\p{L}\p{M}\p{N}_\p{So}\p{Sk}\x{200D}\x{FE0F}]+)+"#)
    private static let mentions = regex(#"(?<![A-Za-z0-9_.%+\-/])@[A-Za-z0-9_][A-Za-z0-9_.]*"#)
    private static let links = regex(##"""
        (?xi)
        (?: https?:// | (?<![a-z0-9_@./\-]) www\. )
        (?: [^\s/?\#:@]+ (?: :[^\s/?\#@]* )? @ )?
        (?: [\p{L}\p{M}\p{N}_\-]+ \. )*  (?: [a-z0-9\-]+ | [\p{L}\p{M}]+ | \[[0-9a-f:.]+\] )
        (?: :\d+ )?
        (?: [/?\#] (?: (?! (?<![a-z0-9=/?&:\#%+._~\-]) (?:https?://|www\.) ) [^\s<>"\x{201C}\x{201D}] )* )?
        """##)

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func ranges(of pattern: NSRegularExpression, in text: String) -> [Substring] {
        text.matches(of: pattern).map { text[$0] }
    }

    private static func withoutLinks(_ text: String) -> String {
        links.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    private static let sentenceMarks = Set<Character>(".,!?:;'*~`…、。，！？」』）\u{2019}")

    private static func trimmed(_ link: Substring) -> Substring {
        var unpaired: [Character: Int] = [:]
        for c in link {
            switch c {
            case "(": unpaired[")", default: 0] -= 1
            case "[": unpaired["]", default: 0] -= 1
            case ")", "]": unpaired[c, default: 0] += 1
            default: break
            }
        }
        var link = link
        while let last = link.last {
            if let closers = unpaired[last], closers > 0 { unpaired[last] = closers - 1 } else if !sentenceMarks.contains(last) { break }
            link.removeLast()
        }
        return link
    }

    private static func withLowercasedHost(_ link: Substring) -> String {
        let hostStart = link.range(of: "://")?.upperBound ?? link.startIndex
        let hostEnd = link[hostStart...].firstIndex { "/?#".contains($0) } ?? link.endIndex
        return link[..<hostEnd].lowercased() + link[hostEnd...]
    }
}

private extension String {
    func matches(of pattern: NSRegularExpression) -> [Range<String.Index>] {
        pattern.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self) }
    }
}
