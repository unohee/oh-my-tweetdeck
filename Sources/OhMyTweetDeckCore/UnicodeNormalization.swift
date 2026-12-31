/// Unicode's canonical composition (NFC, https://www.unicode.org/reports/tr15/) from tables of its
/// own. The system's data depends on the macOS version, and a mark it does not know yet changes
/// what composes around it, so the same post would get another length on another Mac.
enum UnicodeNormalization {
    static func composed(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x300 }) else { return text }
        var points: [UInt32] = []
        for scalar in text.unicodeScalars { decompose(scalar.value, into: &points) }
        sortMarks(&points)
        var result = String.UnicodeScalarView()
        result.append(contentsOf: compose(points).compactMap(Unicode.Scalar.init))
        return String(result)
    }

    private static func decompose(_ point: UInt32, into points: inout [UInt32]) {
        if Hangul.syllables.contains(point) {
            points += Hangul.parts(of: point)
        } else if let replacement = Tables.replaced[point] {
            points += replacement
        } else if let pair = Tables.pairs[point] {
            decompose(pair.first, into: &points)
            points.append(pair.second)
        } else {
            points.append(point)
        }
    }

    private static func sortMarks(_ points: inout [UInt32]) {
        var start = 0
        while start < points.count {
            guard Tables.markClass(points[start]) > 0 else { start += 1; continue }
            let end = points[start...].firstIndex { Tables.markClass($0) == 0 } ?? points.count
            let sorted = points[start..<end].enumerated().sorted {
                (Tables.markClass($0.element), $0.offset) < (Tables.markClass($1.element), $1.offset)
            }
            points.replaceSubrange(start..<end, with: sorted.map(\.element))
            start = end
        }
    }

    private static func compose(_ points: [UInt32]) -> [UInt32] {
        var result: [UInt32] = []
        var starter: Int?
        for point in points {
            let markClass = Tables.markClass(point)
            if let starter {
                let isAdjacent = result.count == starter + 1
                let isReachable = isAdjacent || (markClass > 0 && Tables.markClass(result[result.count - 1]) < markClass)
                if isReachable, let both = Hangul.composed(result[starter], point)
                    ?? Tables.composed[Pair(first: result[starter], second: point)] {
                    result[starter] = both
                    continue
                }
            }
            if markClass == 0 { starter = result.count }
            result.append(point)
        }
        return result
    }

    private struct Pair: Hashable {
        let first: UInt32, second: UInt32
    }

    private enum Hangul {
        static let syllables: ClosedRange<UInt32> = 0xAC00...0xD7A3
        private static let leads: Range<UInt32> = 0x1100..<0x1113, vowels: Range<UInt32> = 0x1161..<0x1176
        private static let finals: Range<UInt32> = 0x11A8..<0x11C3

        static func parts(of syllable: UInt32) -> [UInt32] {
            let index = syllable - 0xAC00, final = index % 28
            let open = [0x1100 + index / 588, 0x1161 + index % 588 / 28]
            return final == 0 ? open : open + [0x11A7 + final]
        }

        static func composed(_ first: UInt32, _ second: UInt32) -> UInt32? {
            if leads.contains(first), vowels.contains(second) {
                return 0xAC00 + ((first - 0x1100) * 21 + second - 0x1161) * 28
            }
            guard syllables.contains(first), (first - 0xAC00) % 28 == 0, finals.contains(second) else { return nil }
            return first + second - 0x11A7
        }
    }

    private enum Tables {
        static let composed: [Pair: UInt32] = Dictionary(
            uniqueKeysWithValues: entries(UnicodeNormalizationTables.composed).map { entry in
                (Pair(first: entry[0], second: entry[1]), entry[2])
            })
        static let pairs: [UInt32: Pair] = Dictionary(uniqueKeysWithValues: composed.map { ($1, $0) })
        static let replaced: [UInt32: [UInt32]] = Dictionary(
            uniqueKeysWithValues: entries(UnicodeNormalizationTables.replaced).map { ($0[0], Array($0.dropFirst())) })

        private static let markClasses: [UInt32: Int] = {
            var classes: [UInt32: Int] = [:]
            for (index, ranges) in UnicodeNormalizationTables.marks.split(separator: " ").enumerated() {
                for range in ranges.split(separator: ",") {
                    let ends = numbers(range, separatedBy: "-")
                    for point in ends[0]...ends[ends.count - 1] { classes[point] = index + 1 }
                }
            }
            return classes
        }()

        /// 0 for a character that is no combining mark.
        static func markClass(_ point: UInt32) -> Int { point < 0x300 ? 0 : markClasses[point] ?? 0 }

        private static func entries(_ table: String) -> [[UInt32]] {
            table.split(separator: " ").map { numbers($0, separatedBy: "+=") }
        }

        private static func numbers(_ text: Substring, separatedBy separators: String) -> [UInt32] {
            text.split { separators.contains($0) }.map { UInt32($0, radix: 16)! }
        }
    }
}
