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

    /// The composer counts on every keystroke; a pattern that backtracks would take minutes here.
    @Test func longDraftsWithoutSpacesStayFast() {
        let start = ContinuousClock.now
        for unit in ["a", "日", "a.", "(", "a.com한."] {
            _ = TextMetrics.length(of: "a.co/" + String(repeating: unit, count: 10_000) + ".com", for: .x)
        }
        #expect(ContinuousClock.now - start < .seconds(20))
    }
}
