import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct ServiceLimitsTests {
    func problems(_ text: String, _ service: Service, image: String = "https://e.com/a.jpg") -> [DraftProblem] {
        DraftValidator.problems(PostDraft(text: text, typedImageAddress: image, attachment: nil, targets: [service]), for: service)
    }

    func list(_ count: Int, _ make: (Int) -> String) -> String { (1...count).map(make).joined(separator: " ") }

    @Test func hashtagsAreLimitedOnInstagramOnly() {
        #expect(problems(list(30) { "#a\($0)" }, .instagram) == [])
        let over = list(31) { "#a\($0)" }
        #expect(problems(over, .instagram) == [.tooManyHashtags(31, limit: 30)])
        #expect(problems(over, .threads) == [])
        #expect(problems(over, .x) == [])
    }

    @Test func mentionsAreLimitedOnInstagramOnly() {
        #expect(problems(list(20) { "@user.\($0)" }, .instagram) == [])
        let over = list(21) { "@user.\($0)" }
        #expect(problems(over, .instagram) == [.tooManyMentions(21, limit: 20)])
        #expect(problems(over, .threads) == [])
        #expect(problems(over, .x) == [])
    }

    @Test func linksAreLimitedOnThreadsOnly() {
        #expect(problems(list(5) { "https://e.com/\($0)" }, .threads) == [])
        let over = list(6) { "https://e.com/\($0)" }
        #expect(problems(over, .threads) == [.tooManyLinks(6, limit: 5)])
        #expect(problems(over, .instagram) == [])
        #expect(problems(over, .x) == [])
    }

    @Test func eachLimitHasItsOwnMessage() {
        let all: [DraftProblem] = [.tooLong(over: 31), .tooManyHashtags(31, limit: 30), .tooManyMentions(31, limit: 30),
                                   .tooManyLinks(31, limit: 30), .imageHostPrivate, .imageMustBeHTTPS, .imageRequired]
        #expect(Set(all.map(\.description)).count == all.count)
    }

    @Test(arguments: [
        ("#one #two", 2), ("#one#two", 2), ("(#one), “#two”!", 2), ("#서울 여행#맛집 #東京", 3), ("#हिन्दी #ไทย", 2), ("#☕️ #a_b", 2),
        ("# #! C# a#b &#39;", 0), ("https://e.com/p#part www.e.com/#x", 0),
    ])
    func hashtags(text: String, count: Int) { #expect(PostTokens.hashtagCount(in: text) == count) }

    @Test(arguments: [
        ("@a @b.c_d,@e", 3), ("안녕@user님", 1), ("(@a)", 1), ("@ me@e.com first.last@e.com", 0), ("https://www.threads.com/@user", 0),
    ])
    func mentions(text: String, count: Int) { #expect(PostTokens.mentionCount(in: text) == count) }

    @Test(arguments: [
        ("https://e.com/a https://e.com/a. (https://e.com/a)", 1),
        ("www.e.com 블로그www.e.com, www.f.com", 2),
        ("https://E.com/a https://e.com/a https://e.com/A", 2),
        ("https://e.com와 https://e.com, https://한글.kr", 2),
        ("https://e.com/a,https://e.com/b、https://e.com/c그리고https://e.com/d", 4),
        ("https://e.com/a_(b) https://e.com/한글 https://e.com/영어", 3),
        ("https://e.com/?u=https://f.com/a", 1),
        ("http://u:p@e.com:8080/a https://[2001:db8::1]/a", 2),
        ("e.com me@www.e.com 3.14 https:// www.", 0),
    ])
    func links(text: String, count: Int) {
        #expect(PostTokens.uniqueLinks(in: text).count == count, "\(PostTokens.uniqueLinks(in: text))")
    }

    @Test(arguments: ["localhost", "LOCALHOST.", "app.localhost", "nas", "nas.local", "127.0.0.1", "127.1", "0x7f.0.0.1", "0.0.0.0",
                      "10.1.2.3", "100.64.0.1", "100.127.9.9", "169.254.1.1", "172.16.0.1", "172.31.255.1", "192.168.0.10",
                      "[::1]", "[::]", "[fd12::1]", "[fe80::1]", "[::ffff:192.168.0.1]"])
    func privateImageHostStopsThePost(host: String) {
        #expect(problems("hi", .threads, image: "https://\(host)/a.jpg") == [.imageHostPrivate])
        #expect(problems("hi", .instagram, image: "https://\(host):8443/a.jpg") == [.imageHostPrivate])
        #expect(problems("hi", .x, image: "https://\(host)/a.jpg") == [])
    }

    @Test func fileIsNotOfferedThroughStorageThatCannotBeUsed() {
        let draft = PostDraft(text: "hi", attachment: URL(fileURLWithPath: "/tmp/a.png"), targets: [.threads])
        func problems(_ service: Service, _ why: String?) -> [DraftProblem] { DraftValidator.problems(draft, for: service, canUpload: false, storageProblem: why) }
        #expect(problems(.threads, "Endpoint has no server name") == [.imageStorageUnusable("Endpoint has no server name")])
        #expect(problems(.instagram, nil) == [.imageStorageMissing])
        #expect(problems(.x, "Endpoint has no server name") == [])
    }

    @Test(arguments: ["e.com", "10.e.com", "localhost.e.com", "nas.local.e.com", "192-168-1-5.e.com", "9.255.255.255", "11.0.0.7",
                      "100.63.0.1", "100.128.0.1", "172.15.0.1", "172.32.0.9", "192.169.0.1", "[2001:4860::1]", "[::ffff:8.8.8.8]", "한글.kr"])
    func publicImageHostIsAccepted(host: String) {
        #expect(problems("hi", .threads, image: "https://\(host)/a.jpg") == [])
    }
}
