import Foundation

struct FilterLines {
    private static let lists = ["allowedHandles", "blockedHandles", "handlePatterns", "keywords", "hookPhrases"]
    private static let clefValues = ["avoid", "baseURL", "enabled", "threshold", "want"]

    private(set) var json: [String: Any] = [:]
    private var strings: [String: [String]] = [:]
    private var clef: [String: Any] = [:]

    init(_ data: Data) {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.allSatisfy({ line in Self.lists.filter { line.contains("\"\($0)\"") }.count < 2 }) else { return }
        var list: String?
        for line in lines {
            let (texts, rest) = Self.split(line)
            let ending = rest.trimmingCharacters(in: .whitespaces)
            let isDeep = line.hasPrefix("   ")
            if rest.contains(where: { ":[{".contains($0) }),
               let (name, value) = named(line, among: Self.lists.filter { strings[$0] == nil }) {
                list = name
                strings[name] = Self.split(value).texts
            } else if line.contains(":"), list == nil || (!isDeep && ending.last.map("[{:".contains) == true) {
                list = nil
                readValue(line, nested: isDeep)
            } else if texts.isEmpty, ending == "]" || ending == "]," {
                list = nil
            } else if let list {
                strings[list]? += texts
            }
        }
        for (name, values) in strings { json[name] = values }
        if !clef.isEmpty { json["clef"] = clef }
    }

    private mutating func readValue(_ line: String, nested: Bool) {
        guard let (name, text) = named(line, among: nested ? Self.clefValues : ["enabled"]) else { return }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,:\r"))
        guard let value = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: .fragmentsAllowed))
                ?? Self.split(trimmed).texts.first,
              (value as? NSNumber)?.doubleValue.isFinite != false else { return }
        if nested { clef[name] = value } else { json[name] = value }
    }

    private func named(_ line: String, among names: [String]) -> (name: String, value: String)? {
        for mark in line.indices where ":[{".contains(line[mark]) {
            if let name = name(String(line[..<mark]), among: names) { return (name, String(line[mark...])) }
        }
        return nil
    }

    private func name(_ text: String, among names: [String]) -> String? {
        let letters = text.filter { $0.isASCII && $0.isLetter }
        return names.first { $0 == letters } ?? names.first { Self.isOneEditApart(Array($0), Array(letters)) }
    }

    private static func isOneEditApart(_ a: [Character], _ b: [Character]) -> Bool {
        guard abs(a.count - b.count) <= 1 else { return false }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let end = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        return start + end >= max(a.count, b.count) - 1
    }

    private static func split(_ line: String) -> (texts: [String], rest: String) {
        var texts: [String] = [], rest = ""
        var i = line.startIndex
        while i < line.endIndex {
            guard line[i] == "\"", let end = endOfString(line, from: i),
                  let text = try? JSONDecoder().decode(String.self, from: Data(line[i..<end].utf8)),
                  !text.allSatisfy(\.isWhitespace) || line[end...].first.map({ $0 == "," }) ?? true else {
                rest.append(line[i])
                i = line.index(after: i)
                continue
            }
            texts.append(text)
            i = end
        }
        return (texts, rest)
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
