import Foundation

struct FilterLines {
    private static let lists = ["allowedHandles", "blockedHandles", "handlePatterns", "keywords", "hookPhrases"]
    private static let clefValues = ["avoid", "baseURL", "threshold", "want"]

    private(set) var json: [String: Any] = [:]
    private var strings: [String: [String]] = [:]
    private var clef: [String: Any] = [:]

    init(_ data: Data) {
        let lines = Self.rejoined(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
        guard lines.count > 2, lines.allSatisfy({ line in Self.lists.filter { line.contains("\"\($0)\"") }.count < 3 }) else { return }
        var list: String?
        for line in lines {
            let (texts, rest) = Self.split(line)
            let ending = rest.trimmingCharacters(in: .whitespaces)
            let isDeep = line.prefix(4).filter { $0 == " " }.count >= 3
            let hasMark = rest.contains(where: { ":[{".contains($0) })
            func addTexts(before value: String, except found: String) {
                guard let list else { return }
                let texts = Self.split(String(line.dropLast(value.count))).texts
                    .filter { name($0, among: [found]) == nil }
                strings[list]? += texts
            }
            if !isDeep || hasMark, let (name, value) = named(line, among: Self.lists.filter { strings[$0] == nil }) {
                addTexts(before: value, except: name)
                let hasSecondName = value.contains("\" :")
                list = name
                strings[name] = hasSecondName ? [] : Self.split(value).texts
                if hasSecondName, let (second, value) = named(value, among: Self.lists.filter { strings[$0] == nil }) {
                    list = second
                    strings[second] = Self.split(value).texts
                } else if hasSecondName, let (second, value) = named(value, among: Self.clefValues) {
                    list = nil
                    clef[second] = Self.scalar(value)
                }
            } else if list == nil || rest.contains(":"), let (name, value) = named(line, among: Self.clefValues + ["enabled"]) {
                addTexts(before: value, except: name)
                list = nil
                if name != "enabled" || isDeep { clef[name] = Self.scalar(value) } else { json[name] = Self.scalar(value) }
            } else if !isDeep, ending.last.map("[{:".contains) == true {
                list = nil
            } else if texts.isEmpty, ending == "]" || ending == "]," {
                list = nil
            } else if let open = list {
                strings[open]? += texts
                if rest.contains(":"), ending.hasSuffix("[") || ending.hasSuffix("{") { list = nil }
            }
        }
        for (name, values) in strings { json[name] = values }
        if !clef.isEmpty { json["clef"] = clef }
    }

    private static func rejoined(_ lines: [String]) -> [String] {
        lines.reduce(into: []) { whole, line in
            let isOwnLine = line.hasPrefix("  ") || line.hasPrefix("{") || line.hasPrefix("}")
            if isOwnLine || whole.isEmpty { whole.append(line) } else { whole[whole.count - 1] += line }
        }
    }

    private static func scalar(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,:\r"))
        guard let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: .fragmentsAllowed) else {
            return split(trimmed).texts.first
        }
        return (value as? NSNumber)?.doubleValue.isFinite == false ? nil : value
    }

    private func named(_ line: String, among names: [String]) -> (name: String, value: String)? {
        var best: (name: String, value: String)?
        var quotes = 0
        for i in line.indices {
            if line[i] == "\"" { quotes += 1 }
            if quotes > 2, best != nil { break }
            guard ":[{".contains(line[i]), let name = name(String(line[..<i]), among: names) else { continue }
            best = (name, String(line[i...]))
        }
        if best == nil, let first = Self.split(line).texts.first, let end = line.range(of: "\"\(first)\""),
           let name = name(first, among: names) {
            best = (name, String(line[end.upperBound...]))
        }
        return best
    }

    private func name(_ text: String, among names: [String]) -> String? {
        let letters = text.filter { $0.isASCII && $0.isLetter }
        if let exact = names.first(where: letters.hasSuffix) { return exact }
        let near = names.map { (name: $0, edits: Self.edits(from: Array($0), to: Array(letters))) }
        return near.filter { $0.edits <= min(3, ($0.name.count + 1) / 3) }.min { $0.edits < $1.edits }?.name
    }

    private static func edits(from a: [Character], to b: [Character]) -> Int {
        guard abs(a.count - b.count) <= 3 else { return .max }
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let cost = min(diagonal + (a[i] == b[j] ? 0 : 1), row[j] + 1, row[j + 1] + 1)
                diagonal = row[j + 1]
                row[j + 1] = cost
            }
        }
        return row[b.count]
    }

    private static func split(_ line: String) -> (texts: [String], rest: String) {
        var texts: [String] = [], rest = ""
        var i = line.startIndex
        while i < line.endIndex {
            guard line[i] == "\"", let end = endOfString(line, from: i),
                  let text = try? JSONDecoder().decode(String.self, from: Data(line[i..<end].utf8)),
                  isWholeEntry(text, after: line[..<i]) || line[end...].first.map(" ,:[]{}\\\"".contains) ?? true || endOfString(line, from: line.index(before: end)) == nil else {
                rest.append(line[i])
                i = line.index(after: i)
                continue
            }
            texts.append(text)
            // `"a"b",`: a lost piece joined two entries, and either one may be the whole one.
            if line[end...].first.map(" ,:[]{}\\\"".contains) == false, let next = endOfString(line, from: line.index(before: end)),
               line[next...].allSatisfy({ " ,]".contains($0) }), line.distance(from: end, to: next) > 3,
               let other = try? JSONDecoder().decode(String.self, from: Data("\"\(line[end..<next])".utf8)) {
                texts.append(other)
                i = next
                continue
            }
            i = end
        }
        return (texts, rest)
    }

    private static func isWholeEntry(_ text: String, after indent: Substring) -> Bool {
        (indent.isEmpty || indent.hasSuffix(": ") || (indent.count >= 4 && indent.allSatisfy { $0 == " " }))
            && text.first?.isWhitespace == false && text.last?.isWhitespace == false
    }

    private static func endOfString(_ line: String, from start: String.Index) -> String.Index? {
        var i = line.index(after: start)
        while i < line.endIndex {
            if line[i] == "\"" { return line.index(after: i) }
            i = line.index(i, offsetBy: line[i] == "\\" ? 2 : 1, limitedBy: line.endIndex) ?? line.endIndex
        }
        return nil
    }
}
