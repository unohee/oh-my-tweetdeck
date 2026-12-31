import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct XLengthTests {
    /// Texts with the weightedLength of twitter-text 3.1.0, written by testing/twitter_text_270101_v1.js.
    /// Read with JSONDecoder: JSONSerialization drops a leading U+FEFF.
    private struct Reference: Decodable {
        let text: String
        let length: Int

        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            text = try pair.decode(String.self)
            length = try pair.decode(Int.self)
        }
    }

    @Test func agreesWithTwitterTextOnTheCorpus() throws {
        let file = try #require(Bundle.module.url(forResource: "x-lengths", withExtension: "json"))
        let corpus = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: file))
        #expect(corpus.count > 4000)
        for reference in corpus {
            #expect(TextMetrics.length(of: reference.text, for: .x) == reference.length, "\(reference.text.debugDescription)")
        }
    }

    @Test(arguments: [
        ("README.md is a link", 23 + 10), ("main.swift is not", 17), ("naver.com에서", 23 + 4), ("한국.com", 8), ("http://한국.com", 23),
        ("가나.한국", 9), ("me@example.com", 14), ("https://t.co/abc/def", 23 + 4),
        ("https://example.com/a.(b)", 23 + 4), ("https://example.com/a(b)", 23),
    ])
    func knowsWhatXMakesALink(text: String, length: Int) {
        #expect(TextMetrics.length(of: text, for: .x) == length)
    }

    @Test func composesBeforeCounting() {
        #expect(TextMetrics.length(of: "e\u{301}", for: .x) == 1)
        #expect(TextMetrics.length(of: "\u{1112}\u{1161}\u{11AB}", for: .x) == 2)
        #expect(TextMetrics.length(of: "\u{AC00}\u{11A8}", for: .x) == 2)
    }

    /// U+05C9 is a mark since Unicode 18, which macOS 26 does not know: its own NFC leaves "i" and
    /// U+030C apart here.
    @Test func composesAroundMarksNewerThanTheSystem() {
        #expect(UnicodeNormalization.composed("i\u{5C9}\u{30C}").unicodeScalars.map(\.value) == [0x1D0, 0x5C9])
        #expect(TextMetrics.length(of: "i\u{5C9}\u{30C}", for: .x) == 2)
    }

    @Test func keepsTheOrderOfMarksThatBlockEachOther() {
        let texts: [(String, [UInt32])] = [
            ("a\u{301}\u{323}", [0x1EA1, 0x301]), ("a\u{300}\u{301}", [0xE0, 0x301]), ("\u{344}", [0x308, 0x301]),
            ("\u{D55C}\u{11A8}", [0xD55C, 0x11A8]), ("\u{AC00}\u{302}\u{11A8}", [0xAC00, 0x302, 0x11A8]), ("\u{958}", [0x915, 0x93C]),
        ]
        for (text, points) in texts {
            #expect(UnicodeNormalization.composed(text).unicodeScalars.map(\.value) == points)
        }
    }

    /// The composer counts on every keystroke; a pattern that backtracks would take minutes here.
    @Test func longDraftsWithoutSpacesStayFast() {
        let start = ContinuousClock.now
        for unit in ["a", "日", "a.", "(", "a.com한."] {
            _ = TextMetrics.length(of: "a.co/" + String(repeating: unit, count: 10_000) + ".com", for: .x)
        }
        #expect(ContinuousClock.now - start < .seconds(20))
    }
}
