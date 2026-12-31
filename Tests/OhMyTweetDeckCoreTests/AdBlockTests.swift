import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct AdBlockTests {
    @Test func labelMatchIsWholeTextOnly() {
        #expect(AdBlock.isAdLabel("Ad"))
        #expect(AdBlock.isAdLabel("  Promoted\n"))
        #expect(AdBlock.isAdLabel("광고"))
        #expect(!AdBlock.isAdLabel("sponsored by my cat"))
        #expect(!AdBlock.isAdLabel("add"))
        #expect(!AdBlock.isAdLabel(""))
    }

    @Test func labelsAreLowercaseAndUnique() {
        #expect(AdBlock.labels.allSatisfy { $0 == $0.lowercased() && !$0.isEmpty })
        #expect(Set(AdBlock.labels).count == AdBlock.labels.count)
    }

    @Test func labelsJSONIsAnArrayOfTheLabels() throws {
        let decoded = try JSONDecoder().decode([String].self, from: Data(AdBlock.labelsJSON.utf8))
        #expect(decoded == AdBlock.labels)
    }

    @Test func onByDefaultAndFollowsTheStoredValue() throws {
        let suite = "adblock-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AdBlock.isEnabled(in: defaults))
        defaults.set(false, forKey: AdBlock.defaultsKey)
        #expect(!AdBlock.isEnabled(in: defaults))
        defaults.set(true, forKey: AdBlock.defaultsKey)
        #expect(AdBlock.isEnabled(in: defaults))
    }
}
