import Foundation
import Testing
@testable import OhMyTweetDeckCore

private func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omt-durability-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func files(_ store: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: store.deletingLastPathComponent().path).sorted()
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite struct ColumnFileTests {
    let a = "{\"id\":\"11111111-1111-4111-8111-111111111111\",\"service\":\"x\",\"feed\":{\"title\":\"A\",\"path\":\"/a\"},\"width\":400}"
    let b = "{\"id\":\"22222222-2222-4222-8222-222222222222\",\"service\":\"threads\",\"feed\":{\"title\":\"B\",\"path\":\"/b\"},\"width\":400}"
    let c = "{\"id\":\"33333333-3333-4333-8333-333333333333\",\"service\":\"youtube\",\"feed\":{\"title\":\"C\",\"path\":\"/c\"},\"width\":400}"

    private func store(_ text: String) throws -> ColumnStore {
        let store = ColumnStore(fileURL: try folder().appendingPathComponent("columns.json"))
        try Data(text.utf8).write(to: store.fileURL)
        return store
    }

    @Test func onlyUnreadableColumnsAreLost() throws {
        let strange = [
            "{\"service\":\"bluesky\",\"feed\":{\"title\":\"S\",\"path\":\"/s\"}}", "{\"service\":\"x\",\"feed\":null}",
            "{\"service\":\"x\",\"feed\":{\"title\":\"no path\"}}", "null", "7", "\"text\"", "[]",
        ]
        for entry in strange {
            #expect(try store("[\(a),\(entry),\(b)]").load().map(\.feed.path) == ["/a", "/b"], "\(entry)")
        }
    }

    @Test func aBadDetailDoesNotCostTheColumn() throws {
        let columns = try store("""
        [{"id":7,"service":"x","feed":{"title":"A","path":"/a"},"width":"wide"},{"service":"x","feed":{"title":null,"path":"/b"},"width":9000}]
        """).load()
        #expect(columns.map(\.feed.path) == ["/a", "/b"])
        #expect(columns.map(\.width) == [Column.defaultWidth, Column.widthRange.upperBound])
        #expect(columns[1].feed.title == "/b")
    }

    @Test(arguments: [
        "[A,B,{\"service\":\"x\",\"feed\":{\"ti", "[A,B", "[A,B,]", "[A B]", "[A,,B]", "[A,<<<<<<< mine,B]", "[A,{\"service\" \"x\"},B]",
        "\u{FEFF}[A,B]", "// deck\n[A,B]", "[A,{\"id\":\"x\",B]", "[A,{\"id\":\"x,B]", "{\"version\":2,\"columns\":[A,B]}",
    ])
    func columnsOfBrokenJSONSurvive(shape: String) throws {
        let text = shape.replacingOccurrences(of: "A", with: a).replacingOccurrences(of: "B", with: b)
        #expect(try store(text).load().map(\.feed.path) == ["/a", "/b"])
    }

    @Test func twoColumnsNeverShareAnID() throws {
        let columns = try store("[\(a),\(a),\(b)]").load()
        #expect(columns.map(\.feed.path) == ["/a", "/a", "/b"])
        #expect(Set(columns.map(\.id)).count == 3)
    }

    @Test(arguments: [
        "[A,{\"service\":\"bluesky\"}]", "[A,", "garbage", "", "{\"version\":2,\"columns\":[A]}",
        "[{\"service\":\"x\",\"feed\":{\"title\":\"A\",\"path\":\"/a\"},\"muted\":true}]",
    ])
    func theOriginalIsKeptOnceBeforeTheFirstSave(shape: String) throws {
        let text = shape.replacingOccurrences(of: "A", with: a)
        let store = try store(text)
        let columns = store.load()
        #expect(try files(store.fileURL) == ["columns.json"])
        try store.save(columns)
        try store.save(columns + columns)
        #expect(try files(store.fileURL) == ["columns.json", "columns.original-1.json"])
        #expect(try Data(contentsOf: store.fileURL.deletingLastPathComponent().appendingPathComponent("columns.original-1.json")) == Data(text.utf8))
        try Data("other damage".utf8).write(to: store.fileURL)
        try store.save(columns)
        #expect(try files(store.fileURL) == ["columns.json", "columns.original-1.json", "columns.original-2.json"])
    }

    @Test func aReadableFileLeavesNoCopy() throws {
        let store = try store("[\(a),\(b),\(c)]")
        for _ in 0..<3 { try store.save(Array(store.load().reversed())) }
        let old = try self.store("[{\"id\":\"11111111-1111-4111-8111-111111111111\",\"service\":\"x\",\"feed\":{\"title\":\"A\",\"path\":\"/a\"}}]")
        try old.save(old.load())
        #expect(try files(store.fileURL) == ["columns.json"])
        #expect(try files(old.fileURL) == ["columns.json"])
    }

    @Test func nothingIsWrittenWhenTheOriginalCannotBeKept() throws {
        let store = try store("[\(a),{\"service\":\"bluesky\"}]")
        let dir = store.fileURL.deletingLastPathComponent().path
        let before = try Data(contentsOf: store.fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir) }
        #expect(throws: (any Error).self) { try store.save(store.load()) }
        #expect(try Data(contentsOf: store.fileURL) == before)
    }

    @Test func aFileThatCannotBeOpenedIsMovedAside() throws {
        let store = try store("[\(a)]")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.fileURL.path)
        try store.save(store.load())
        #expect(try files(store.fileURL) == ["columns.json", "columns.original-1.json"])
    }

    /// Any damage: reading never crashes, and a column outside the damage is still there.
    @Test func randomDamageCostsNoOtherColumn() throws {
        var random = Seeded(state: 19)
        let original = Array("[\(a),\(b),\(c)]".utf8)
        for _ in 0..<3000 {
            var bytes = original
            let at = Int.random(in: 0..<bytes.count, using: &random)
            switch Int.random(in: 0..<4, using: &random) {
            case 0: bytes[at] = UInt8.random(in: 0...255, using: &random)
            case 1: bytes.remove(at: at)
            case 2: bytes.insert("[]{}\",:\\".utf8.randomElement(using: &random)!, at: at)
            default: bytes = Array(bytes[..<at])
            }
            let isCut = bytes.count == at
            let ids = Set(ColumnStore.read(Data(bytes)).map(\.id.uuidString))
            var start = 1
            for column in [a, b, c] {
                let end = start + column.utf8.count
                if end <= at || (start > at && !isCut) {
                    #expect(ids.contains(String(column.dropFirst(7).prefix(36))), "\(String(decoding: bytes, as: UTF8.self))")
                }
                start = end + 1
            }
        }
    }

    @Test(arguments: [String(repeating: "[", count: 200_000), "[1e999,-1e999,NaN,1E400]", "[{\"width\":1e999}]", "[\"\\ud800\"]", "[\"\\"])
    func hostileJSONDoesNotCrash(text: String) throws {
        let store = try store(text)
        #expect(store.load().map(\.service) == Column.defaultDeck.map(\.service))
        try store.save(store.load())
    }
}

@Suite struct FilterFileTests {
    private func store(_ text: String) throws -> FilterRuleStore {
        let store = FilterRuleStore(fileURL: try folder().appendingPathComponent("filters.json"))
        try Data(text.utf8).write(to: store.fileURL)
        return store
    }

    @Test func oneBadValueKeepsTheRest() throws {
        let text = "{\"enabled\":\"yes\",\"blockedHandles\":[\"a\",3,\"b\"],\"keywords\":{},\"hookPhrases\":[],\"clef\":{\"avoid\":\"mine\",\"threshold\":\"x\"}}"
        let store = try store(text)
        let rules = store.load()
        #expect(rules.enabled)
        #expect(rules.blockedHandles == ["a", "b"])
        #expect(rules.keywords.isEmpty && rules.hookPhrases.isEmpty)
        #expect(rules.clef.avoid == "mine" && rules.clef.threshold == ClefSettings().threshold)
        try store.save(rules)
        #expect(try files(store.fileURL) == ["filters.json", "filters.original-1.json"])
    }

    @Test func aTruncatedFileKeepsWhatCameBefore() throws {
        let rules = try store("{\"allowedHandles\":[\"friend\"],\"blockedHandles\":[\"a\",\"b\",\"c").load()
        #expect(rules.allowedHandles == ["friend"])
        #expect(rules.blockedHandles == ["a", "b"])
    }

    @Test(arguments: [
        ("\"blockedHandles\" : [", "\"blockedHan dles\" : ["), ("\"blockedHandles\" : [", "\"blokedHandles : ["),
        ("\"blockedHandles\" : [", "\"blockedHandles\" : "), ("\"clef\" : {", "\"clef\"@: {"), ("\"clef\" : {", "\"clef : "),
        ("\"b1\",", "\"b1\",]"), ("\"a2\"\n  ],", "\"a2\"\n  ,"), ("\"handlePatterns\" : [", "\"handlePatterns\" : "),
    ])
    func damageStaysOnItsLine(whole: String, damaged: String) throws {
        let store = try store("")
        var rules = FilterRules(enabled: false, allowedHandles: ["a1", "a2"], blockedHandles: ["b1", "b2"], keywords: ["keywords", "k: 1"])
        rules.clef.avoid = "mine: \"this\""
        try FileManager.default.removeItem(at: store.fileURL)
        try store.save(rules)
        let text = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        #expect(text.contains(whole))
        try Data(text.replacingOccurrences(of: whole, with: damaged).utf8).write(to: store.fileURL)
        #expect(store.load() == rules)
        try store.save(rules)
        #expect(try files(store.fileURL) == ["filters.json", "filters.original-1.json"])
    }

    /// Every way to lose, add or change one character of a list.
    @Test func oneWrongCharacterCostsOnlyItsOwnEntry() throws {
        let rules = FilterRules(allowedHandles: ["a1", "a2"], blockedHandles: ["b1", "b2"], handlePatterns: ["p1"],
                                keywords: ["k1", "k2"], hookPhrases: ["h1"], clef: ClefSettings(avoid: "c1"))
        let store = try store("")
        try FileManager.default.removeItem(at: store.fileURL)
        try store.save(rules)
        let whole = Array(try Data(contentsOf: store.fileURL))
        let entries = ["a1", "a2", "b1", "b2", "p1", "k1", "k2", "h1", "c1"].map { entry -> (String, Range<Int>) in
            let quoted = Array("\"\(entry)\"".utf8)
            let start = whole.indices.first { whole[$0...].starts(with: quoted) }!
            return (entry, start..<start + quoted.count)
        }
        var lost: [String] = []
        for at in whole.indices {
            var damaged = [whole]
            damaged[0].remove(at: at)
            for mark in "[]{}\",:\\ x\n".utf8 {
                damaged.append(whole)
                damaged[damaged.count - 1].insert(mark, at: at)
                damaged.append(whole)
                damaged[damaged.count - 1][at] = mark
            }
            for bytes in damaged {
                let read = FilterRuleStore.read(Data(bytes))
                let found = ["a": read.allowedHandles, "b": read.blockedHandles, "p": read.handlePatterns,
                             "k": read.keywords, "h": read.hookPhrases, "c": [read.clef.avoid]]
                for (entry, range) in entries where !range.contains(at) && !found[String(entry.prefix(1))]!.contains(entry) {
                    lost.append("\(entry) in \(String(decoding: bytes[max(0, at - 20)..<min(bytes.count, at + 20)], as: UTF8.self))")
                }
            }
        }
        #expect(lost.isEmpty, "\(lost.count) lost, such as \(lost.prefix(5))")
    }

    @Test func aDamagedOneLineFileMixesNoLists() throws {
        let rules = try store("{\"allowedHandles\":[\"a\"],\"blockedHandles\":[\"b\"],\"keywords\":[\"k\"").load()
        #expect(rules.allowedHandles == ["a"] && rules.blockedHandles == ["b"] && rules.keywords == ["k"])
    }

    @Test func anOlderFileLeavesNoCopy() throws {
        let store = try store("{\"blockedHandles\":[\"a\"],\"clef\":{\"avoid\":\"mine\"}}")
        try store.save(store.load())
        #expect(try files(store.fileURL) == ["filters.json"])
        #expect(store.load().blockedHandles == ["a"])
    }
}

@Suite struct PageAddressTests {
    @Test(arguments: [
        (Service.x, "/home", "https://x.com/home"), (.x, "search?q=swift&f=live", "https://x.com/search?q=swift&f=live"),
        (.x, "https://x.com/search?q=%23swift", "https://x.com/search?q=%23swift"), (.x, " HTTPS://X.com/jack \n", "https://x.com/jack"),
        (.x, "https://twitter.com/jack/status/1?s=20", "https://x.com/jack/status/1?s=20"), (.x, "mobile.twitter.com/jack", "https://x.com/jack"),
        (.x, "https://x.com", "https://x.com/"), (.x, "x.com?a=1", "https://x.com/?a=1"), (.x, "/https://x.com/jack", "https://x.com/jack"),
        (.threads, "@zuck", "https://www.threads.com/@zuck"), (.threads, "https://www.threads.net/@zuck/post/a", "https://www.threads.com/@zuck/post/a"),
        (.threads, "/search?q=한글", "https://www.threads.com/search?q=%ED%95%9C%EA%B8%80"), (.instagram, "/explore/%zz", "https://www.instagram.com/explore/%25zz"),
        (.youtube, "https://m.youtube.com/watch?v=a#t=1", "https://www.youtube.com/watch?v=a#t=1"),
        (.youtube, "https://youtu.be/dQw4w9WgXcQ?t=10", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10"),
        (.youtube, "https://www.youtube.com:443/shorts", "https://www.youtube.com/shorts"), (.x, "", "https://x.com/"),
        (.x, "/jack\nstatus", "https://x.com/jackstatus"),
    ])
    func opensTheTypedPage(service: Service, typed: String, page: String) {
        #expect(service.page(for: typed).absoluteString == page)
        #expect(Column(service: service, feed: Feed(title: "t", path: typed)).url.absoluteString == page)
        #expect(service.foreignHost(in: typed) == nil)
        #expect(Column(service: service, feed: service.feed(for: typed)).url.absoluteString == page)
    }

    @Test(arguments: [
        "//evil.com/a", "https://evil.com/a", "https://x.com@evil.com/", "https://x.com.evil.com/", "\\\\evil.com", "/\\evil.com", "@evil.com",
        ":80", "https://x.com:8080/a", "https:evil.com", "javascript:alert(1)", "[::1]", "%", "https://", "..//..//evil.com", "https://youtu.be/a",
    ])
    func neverLeavesTheService(typed: String) {
        let url = Column(service: .x, feed: Feed(title: "t", path: typed)).url
        #expect(url.scheme == "https" && url.host == "x.com" && url.port == nil && url.user == nil, "\(url)")
    }

    @Test func anotherSitesAddressIsNamed() {
        #expect(Service.x.foreignHost(in: "https://www.threads.com/@zuck") == "www.threads.com")
        #expect(Service.instagram.foreignHost(in: "http.x") == nil)
        #expect(Service.x.foreignHost(in: "/search?q=https://example.com") == nil)
        #expect(Service.x.feed(for: "https://x.com/search?q=%23swift").title == "/search?q=#swift")
    }
}
