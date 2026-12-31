import Foundation

/// X's weighted length, the same number twitter-text 3.1.0 returns as `weightedLength`.
///
/// A port of its `parseTweet` and `extractUrlsWithIndices`. The regular expressions are replaced by
/// one pass over the UTF-16 units, so the time grows with the length of the text and nothing more.
///
/// Copyright 2018 Twitter, Inc. Licensed under the Apache License, Version 2.0
/// (http://www.apache.org/licenses/LICENSE-2.0), changed as described above.
enum XTextLength {
    static func of(_ text: String) -> Int {
        // Foundation's own NFC leaves a Hangul syllable and a final consonant after it apart.
        let normalized = text.applyingTransform(StringTransform("Any-NFC"), reverse: false)
            ?? text.precomposedStringWithCanonicalMapping
        let units = Array(normalized.utf16)
        let urls = Dictionary(XURLScanner(units).urls(), uniquingKeysWith: { _, last in last })
        let emoji = emojiLengths(in: normalized)
        var total = 0, i = 0
        while i < units.count {
            if let length = urls[i] {
                total += 23
                i += length
            } else if let length = emoji[i] {
                total += 2
                i += length
            } else {
                total += isLight(units[i]) ? 1 : 2
                i += UTF16.isLeadSurrogate(units[i]) ? 2 : 1
            }
        }
        return total
    }

    private static func isLight(_ unit: UInt16) -> Bool {
        switch unit {
        case 0...4351, 8192...8205, 8208...8223, 8242...8247: return true
        default: return false
        }
    }

    private static let emojiPattern = try! NSRegularExpression(pattern: TwitterTextTables.emoji)

    private static func emojiLengths(in text: String) -> [Int: Int] {
        let matches = emojiPattern.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
        return Dictionary(uniqueKeysWithValues: matches.map { ($0.range.location, $0.range.length) })
    }
}

/// Finds the links of a post the way twitter-text's `extractUrl` pattern does, including what it
/// makes of odd input. Offsets are UTF-16 units.
private struct XURLScanner {
    private let text: [UInt16]
    /// For each position, where the longest domain that starts there ends.
    private let domainEnds: [Int?]

    init(_ text: [UInt16]) {
        self.text = text
        domainEnds = text.contains(Unit.dot) ? Self.domainEnds(in: text[...]) : []
    }

    /// Start and length of every link. Lengths follow twitter-text, which counts a link without a
    /// scheme from its last ASCII-only domain.
    func urls() -> [(Int, Int)] {
        guard !domainEnds.isEmpty else { return [] }
        var found: [(Int, Int)] = []
        var next = 0
        while next < text.count {
            guard let match = match(from: next) else { break }
            found += links(in: match)
            next = match.end
        }
        return found
    }

    private struct Match {
        var start: Int
        var schemeLength: Int
        var domain: Range<Int>
        var hasPath: Bool
        var end: Int
    }

    private func match(from: Int) -> Match? {
        for i in from..<text.count {
            if UnitClass.preceding.contains(text[i]), let match = match(at: i + 1) { return match }
            if i == 0, let match = match(at: 0) { return match }
        }
        return nil
    }

    private func match(at start: Int) -> Match? {
        guard start < text.count else { return nil }
        let scheme = schemeLength(at: start)
        guard start + scheme < text.count, let domainEnd = domainEnds[start + scheme] else { return nil }
        var end = domainEnd
        if unit(end) == Unit.colon {
            let port = text[(end + 1)...].prefix { Unit.digits.contains($0) }.count
            if port > 0 { end += 1 + port }
        }
        let hasPath = unit(end) == Unit.slash
        if hasPath { end = pathEnd(from: end + 1) }
        end = queryEnd(from: end)
        return Match(start: start, schemeLength: scheme, domain: (start + scheme)..<domainEnd, hasPath: hasPath, end: end)
    }

    private func links(in match: Match) -> [(Int, Int)] {
        let length = match.end - match.start
        let domain = text[match.domain]
        guard (match.schemeLength > 0 ? match.schemeLength : 8) + length <= 4096, isEncodable(domain) else { return [] }
        if match.schemeLength > 0 {
            guard let shortened = shortenedLength(match) else { return [(match.start, length)] }
            return shortened > 0 ? [(match.start, shortened)] : []
        }
        if match.start > 0, [Unit.hyphen, Unit.underscore, Unit.dot, Unit.slash].contains(text[match.start - 1]) { return [] }

        var found: [(Int, Int)] = []
        var searched = domain.startIndex
        for ascii in Self.asciiDomains(in: domain) {
            // twitter-text looks the name up again, so an earlier copy of the same text wins.
            let start = Self.firstIndex(of: domain[ascii], in: domain[searched...]) ?? ascii.lowerBound
            searched = start + ascii.count
            found.append((start, ascii.count))
        }
        if match.hasPath, let last = found.popLast() { found.append((last.0, last.1 + length - domain.count)) }
        return found
    }

    // MARK: Domains

    /// Filled from the back, because a domain is a label, a dot, and either another domain or a
    /// top-level domain.
    private static func domainEnds(in text: ArraySlice<UInt16>, asciiOnly: Bool = false) -> [Int?] {
        let first = text.startIndex
        var ends = [Int?](repeating: nil, count: text.count)
        var runEnd = text.endIndex, underscore = text.endIndex
        for i in text.indices.reversed() {
            let unit = text[i]
            if unit == Unit.underscore { underscore = i }
            let isLetter = (asciiOnly ? UnitClass.asciiDomain : .domain).contains(unit)
            guard isLetter || (!asciiOnly && (unit == Unit.hyphen || unit == Unit.underscore)) else {
                runEnd = i
                continue
            }
            guard isLetter, runEnd < text.endIndex, text[runEnd] == Unit.dot, runEnd + 1 < text.endIndex,
                  asciiOnly || UnitClass.domain.contains(text[runEnd - 1]) else { continue }
            ends[i - first] = ends[runEnd + 1 - first]
                ?? (underscore < runEnd ? nil : TopLevel.end(in: text, from: runEnd + 1))
        }
        return ends
    }

    private static func asciiDomains(in domain: ArraySlice<UInt16>) -> [Range<Int>] {
        let ends = domainEnds(in: domain, asciiOnly: true)
        var found: [Range<Int>] = []
        var i = domain.startIndex
        while i < domain.endIndex {
            if let end = ends[i - domain.startIndex] {
                found.append(i..<end)
                i = end
            } else { i += 1 }
        }
        return found
    }

    private static func firstIndex(of needle: ArraySlice<UInt16>, in text: ArraySlice<UInt16>) -> Int? {
        text.indices.first { text[$0...].starts(with: needle) }
    }

    /// Every label has to fit a DNS label once it is written in punycode.
    private func isEncodable(_ domain: ArraySlice<UInt16>) -> Bool {
        if domain.starts(with: Unit.punycode), Self.asciiDomains(in: domain).isEmpty { return false }
        return domain.split(separator: Unit.dot, omittingEmptySubsequences: false).allSatisfy {
            (1...63).contains(Punycode.length($0))
        }
    }

    // MARK: Scheme, path and query

    private func schemeLength(at start: Int) -> Int {
        [Unit.https, Unit.http].first { scheme in
            text[start...].prefix(scheme.count).map(Unit.lowercased).elementsEqual(scheme)
        }?.count ?? 0
    }

    /// The path up to its last ending character and any balanced parentheses right after it.
    /// Parentheses after another character, as in "/a.(b)", do not end a path.
    private func pathEnd(from start: Int) -> Int {
        var end = start, i = start
        while let unit = unit(i) {
            if UnitClass.path.contains(unit) {
                i += 1
                if UnitClass.pathEnding.contains(unit) { end = i }
            } else if let close = parenthesesEnd(from: i) {
                if end == i { end = close }
                i = close
            } else { break }
        }
        return end
    }

    /// The end of `(a)` or `(a(b)c)`, the two forms a path may hold.
    private func parenthesesEnd(from open: Int) -> Int? {
        guard unit(open) == Unit.open else { return nil }
        let inner = pathRunEnd(from: open + 1)
        if unit(inner) == Unit.close { return inner > open + 1 ? inner + 1 : nil }
        guard unit(inner) == Unit.open else { return nil }
        let innerEnd = pathRunEnd(from: inner + 1)
        guard innerEnd > inner + 1, unit(innerEnd) == Unit.close else { return nil }
        let end = pathRunEnd(from: innerEnd + 1)
        return unit(end) == Unit.close ? end + 1 : nil
    }

    private func pathRunEnd(from start: Int) -> Int {
        var i = start
        while let unit = unit(i), UnitClass.path.contains(unit) { i += 1 }
        return i
    }

    private func queryEnd(from start: Int) -> Int {
        guard unit(start) == Unit.question else { return start }
        var end = start, i = start + 1
        while let unit = unit(i), UnitClass.query.contains(unit) {
            i += 1
            if UnitClass.queryEnding.contains(unit) { end = i }
        }
        return end
    }

    /// The length of a t.co link, which ends after its code; 0 when the code is too long to be one,
    /// nil when this is another link.
    private func shortenedLength(_ match: Match) -> Int? {
        guard text[match.domain].map(Unit.lowercased) == Unit.shortener, unit(match.domain.upperBound) == Unit.slash else { return nil }
        let start = match.domain.upperBound + 1
        let code = text[start..<match.end].prefix(while: Unit.isAlphanumeric).count
        guard code > 0 else { return nil }
        return code > 40 ? 0 : queryEnd(from: start + code) - match.start
    }

    private func unit(_ i: Int) -> UInt16? { i < text.count ? text[i] : nil }
}

private enum Unit {
    static let dot = UInt16(ascii: "."), colon = UInt16(ascii: ":"), slash = UInt16(ascii: "/")
    static let question = UInt16(ascii: "?"), hyphen = UInt16(ascii: "-"), underscore = UInt16(ascii: "_")
    static let open = UInt16(ascii: "("), close = UInt16(ascii: ")")
    static let digits = UInt16(ascii: "0")...UInt16(ascii: "9")
    static let https = Array("https://".utf16), http = Array("http://".utf16)
    static let shortener = Array("t.co".utf16), punycode = Array("xn--".utf16)

    static func lowercased(_ unit: UInt16) -> UInt16 { (0x41...0x5A).contains(unit) ? unit + 32 : unit }

    static func isAlphanumeric(_ unit: UInt16) -> Bool {
        digits.contains(unit) || (0x61...0x7A).contains(lowercased(unit))
    }
}

private extension UInt16 {
    init(ascii: Unicode.Scalar) { self = UInt16(UInt8(ascii: ascii)) }
}

/// The character classes of twitter-text's patterns.
private struct UnitClass {
    static let preceding = UnitClass(TwitterTextTables.preceding), domain = UnitClass(TwitterTextTables.domain)
    static let asciiDomain = UnitClass(TwitterTextTables.asciiDomain)
    static let path = UnitClass(TwitterTextTables.path), pathEnding = UnitClass(TwitterTextTables.pathEnding)
    static let query = UnitClass(TwitterTextTables.query), queryEnding = UnitClass(TwitterTextTables.queryEnding)

    private let isMember: [Bool]

    private init(_ ranges: TwitterTextTables.Units) {
        var isMember = [Bool](repeating: false, count: 0x10000)
        for range in ranges { for unit in range { isMember[Int(unit)] = true } }
        self.isMember = isMember
    }

    func contains(_ unit: UInt16) -> Bool { isMember[Int(unit)] }
}

private enum TopLevel {
    private static let latin = Set(TwitterTextTables.latinTopLevel.split(separator: " ").map { Array($0.utf16) })
    private static let other = TwitterTextTables.otherTopLevel.split(separator: " ").map { Array($0.utf16) }

    /// The end of the top-level domain at `start`. A listed one must not run into another letter,
    /// digit, `@`, `+` or `-`; Hangul or kanji may follow at once, as in "naver.com에서".
    static func end(in text: ArraySlice<UInt16>, from start: Int) -> Int? {
        let rest = text[start...]
        let run = rest.prefix(while: Unit.isAlphanumeric)
        if !run.isEmpty, isBoundary(text, run.endIndex), latin.contains(run.map(Unit.lowercased)) { return run.endIndex }
        for name in other {
            let end = start + name.count
            if end <= text.endIndex, isBoundary(text, end), rest.prefix(name.count).map(folded).elementsEqual(name) { return end }
        }
        guard rest.prefix(4).map(Unit.lowercased) == Unit.punycode else { return nil }
        let code = rest.dropFirst(4).prefix { Unit.isAlphanumeric($0) || $0 == Unit.hyphen }
        return code.isEmpty ? nil : code.endIndex
    }

    private static func isBoundary(_ text: ArraySlice<UInt16>, _ i: Int) -> Bool {
        guard i < text.endIndex else { return true }
        return !Unit.isAlphanumeric(text[i]) && ![0x40, 0x2B, 0x2D].contains(text[i])
    }

    private static func folded(_ unit: UInt16) -> UInt16 { TwitterTextTables.folds[unit] ?? Unit.lowercased(unit) }
}

/// RFC 3492, only as far as needed to know how long a domain label gets.
private enum Punycode {
    static func length(_ label: ArraySlice<UInt16>) -> Int {
        let ideographicDots: Set<UInt16> = [0x3002, 0xFF0E, 0xFF61]
        let parts = label.split(omittingEmptySubsequences: false) { ideographicDots.contains($0) }
        return parts.map(encodedLength).reduce(parts.count - 1, +)
    }

    private static func encodedLength(_ part: ArraySlice<UInt16>) -> Int {
        guard part.contains(where: { !(0x20...0x7E).contains($0) }) else { return part.count }
        let points = codePoints(part)
        // Every code point takes at least one character, so the exact length no longer matters.
        guard points.count < 64 else { return points.count + 4 }
        let basic = points.filter { $0 < 0x80 }.count
        var length = 4 + basic + (basic > 0 ? 1 : 0)
        var n = 0x80, delta = 0, bias = 72, handled = basic
        while handled < points.count, let next = points.filter({ $0 >= n }).min() {
            delta += (next - n) * (handled + 1)
            n = next
            for point in points {
                if point < n { delta += 1 }
                guard point == n else { continue }
                length += digits(of: delta, bias: bias)
                bias = adapted(delta, count: handled + 1, isFirst: handled == basic)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return length
    }

    private static func digits(of delta: Int, bias: Int) -> Int {
        var rest = delta, k = 36, count = 1
        while true {
            let threshold = min(max(k - bias, 1), 26)
            if rest < threshold { return count }
            rest = (rest - threshold) / (36 - threshold)
            k += 36
            count += 1
        }
    }

    private static func adapted(_ delta: Int, count: Int, isFirst: Bool) -> Int {
        var delta = isFirst ? delta / 700 : delta / 2
        delta += delta / count
        var k = 0
        while delta > 455 {
            delta /= 35
            k += 36
        }
        return k + 36 * delta / (delta + 38)
    }

    /// Lone surrogates stay as they are: a link may start in the middle of an emoji.
    private static func codePoints(_ units: ArraySlice<UInt16>) -> [Int] {
        var points: [Int] = []
        var i = units.startIndex
        while i < units.endIndex {
            if UTF16.isLeadSurrogate(units[i]), i + 1 < units.endIndex, UTF16.isTrailSurrogate(units[i + 1]) {
                points.append(0x10000 + (Int(units[i]) - 0xD800) << 10 + Int(units[i + 1]) - 0xDC00)
                i += 2
            } else {
                points.append(Int(units[i]))
                i += 1
            }
        }
        return points
    }
}
