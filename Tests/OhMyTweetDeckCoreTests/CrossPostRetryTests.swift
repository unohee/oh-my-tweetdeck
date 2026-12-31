import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct CrossPostRetryTests {
    typealias State = CrossPostSession.State

    /// Plays one press of Post and returns the services it sent to and whether the draft cleared.
    func round(_ s: inout CrossPostSession, _ results: [Service: State]) -> (sent: Set<Service>, cleared: Bool) {
        let sent = s.begin()
        var cleared = false
        for service in sent { cleared = s.finish(service, results[service] ?? .failed("down")) || cleared }
        return (sent, cleared)
    }

    @Test func retrySendsOnlyToServicesThatDidNotGetIt() {
        var s = CrossPostSession()
        let first = round(&s, [.x: .posted(nil), .threads: .posted("1")])
        #expect(first.sent == [.x, .threads, .instagram])
        #expect(!first.cleared)
        #expect(s.targets == [.instagram])
        let second = round(&s, [.instagram: .posted("2")])
        #expect(second.sent == [.instagram])
        #expect(second.cleared)
        // The next post goes everywhere again.
        #expect(s.targets == [.x, .threads, .instagram])
        #expect(s.delivered.isEmpty)
    }

    @Test func resultsOfTheEarlierRoundStayVisibleDuringARetry() {
        var s = CrossPostSession()
        _ = round(&s, [.x: .posted(nil), .threads: .posted("1")])
        _ = s.begin()
        #expect(s.outcomes == [.x: .posted(nil), .threads: .posted("1"), .instagram: .sending])
    }

    @Test func unconfirmedIsSkippedAndKeepsTheDraft() {
        var s = CrossPostSession(targets: [.threads, .instagram])
        #expect(!round(&s, [.threads: .unconfirmed("?"), .instagram: .posted("1")]).cleared)
        #expect(s.targets.isEmpty)
        #expect(s.begin().isEmpty)
    }

    @Test func thePersonCanSendToADeliveredServiceAgain() {
        var s = CrossPostSession(targets: [.threads, .instagram])
        _ = round(&s, [.threads: .unconfirmed("?")])
        s.toggle(.threads)
        #expect(s.targets == [.threads, .instagram])
        #expect(s.outcomes[.threads] == nil)
        #expect(round(&s, [.threads: .posted("1"), .instagram: .posted("2")]).cleared)
    }

    @Test func emptyingTheDraftStartsANewPost() {
        var s = CrossPostSession(targets: [.x, .threads])
        _ = round(&s, [.x: .posted(nil)])
        s.draftEmptied()
        #expect(s.targets == [.x, .threads])
        #expect(s.outcomes.isEmpty)
        // A service the person had switched off stays off.
        #expect(!s.targets.contains(.instagram))
    }

    @Test func nothingChangesWhileSending() {
        var s = CrossPostSession(targets: [.x, .threads])
        _ = s.begin()
        #expect(s.begin().isEmpty)
        s.toggle(.x)
        s.draftEmptied()
        #expect(s.targets == [.x, .threads])
        #expect(s.isPosting)
    }

    @Test func aSecondReportForTheSameSendIsIgnored() {
        var s = CrossPostSession(targets: [.x, .threads])
        _ = s.begin()
        _ = s.finish(.x, .posted(nil))
        _ = s.finish(.x, .failed("Cancelled"))
        #expect(s.outcomes[.x] == .posted(nil))
        #expect(!s.targets.contains(.x))
    }

    /// Any sequence of rounds and clicks: a service that got (or may have got) this draft is sent
    /// it again only after the person picked it by hand or emptied the draft.
    @Test func neverDoublesOverRandomHistories() {
        var g = SeededGenerator(state: 42)
        for _ in 0..<5000 {
            var s = CrossPostSession(targets: Set(Service.postTargets.filter { _ in Bool.random(using: &g) }))
            var mayHaveIt: Set<Service> = []
            for _ in 0..<12 {
                switch Int.random(in: 0..<6, using: &g) {
                case 0:
                    let service = Service.postTargets.randomElement(using: &g)!
                    let wasOff = !s.targets.contains(service)
                    s.toggle(service)
                    if wasOff { mayHaveIt.remove(service) }
                case 1:
                    s.draftEmptied()
                    mayHaveIt = []
                default:
                    let sent = s.begin()
                    #expect(sent.isDisjoint(with: mayHaveIt))
                    var cleared = false
                    for service in sent.shuffled(using: &g) {
                        let state = [State.posted("1"), .unconfirmed("?"), .failed("no")].randomElement(using: &g)!
                        if case .failed = state {} else { mayHaveIt.insert(service) }
                        cleared = s.finish(service, state) || cleared
                    }
                    #expect(!s.isPosting)
                    if cleared { mayHaveIt = [] }
                }
            }
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The publish call's answer is lost or useless; the container's status decides.
@Suite struct PublishConfirmationTests {
    /// Runs one publish whose create and readiness steps work. `status`: the container's status
    /// from then on; nil = the status endpoint answers 500.
    func outcome(_ service: Service, publish: (Int, String), status: String?) async -> (PostOutcome, publishes: Int) {
        let ready = (200, #"{"status":"FINISHED","status_code":"FINISHED"}"#)
        let later = status.map { (200, #"{"status":"\#($0)","status_code":"\#($0)"}"#) } ?? (500, "{}")
        let transport = ScriptedTransport([(200, #"{"id":"c1"}"#), ready, publish, later, later, later])
        let publisher: Publisher = service == .threads
            ? ThreadsPublisher(userID: "U", accessToken: "t", transport: transport, polling: noSleep)
            : InstagramPublisher(userID: "U", accessToken: "t", transport: transport, polling: noSleep)
        let draft = PostDraft(text: "hi", imageURL: URL(string: "https://e.com/a.jpg"), targets: [service])
        let result = await CrossPoster().post(draft, using: [publisher])[service]!
        return (result, transport.requests.filter { $0.url!.path.hasSuffix("_publish") }.count)
    }

    func kind(_ outcome: PostOutcome) -> String {
        switch outcome {
        case .posted: return "posted"
        case .unconfirmed: return "unconfirmed"
        case .failed: return "failed"
        }
    }

    static let lost: [(Int, String)] = [
        (500, "{}"), (502, "<html>bad gateway</html>"), (200, "<html>upstream</html>"), (200, "{}"),
        (500, #"{"error":{"message":"backend","code":2}}"#), (400, #"{"error":{"message":"retry","code":2}}"#), (404, "not here"),
    ]

    @Test(arguments: [Service.threads, .instagram])
    func aLostAnswerIsSettledByTheContainerStatus(service: Service) async {
        let expected: [(String?, String)] = [
            ("PUBLISHED", "posted"), ("FINISHED", "failed"), ("ERROR", "failed"), ("EXPIRED", "failed"),
            ("IN_PROGRESS", "unconfirmed"), ("SOMETHING_NEW", "unconfirmed"), (nil, "unconfirmed"),
        ]
        for answer in Self.lost {
            for (status, want) in expected {
                let (result, publishes) = await outcome(service, publish: answer, status: status)
                #expect(kind(result) == want, "\(answer) then \(status ?? "unreadable")")
                #expect(publishes == 1)
            }
        }
    }

    @Test(arguments: [Service.threads, .instagram])
    func aRejectionIsAFailureEvenWhenTheStatusCannotBeRead(service: Service) async {
        let rejection = (400, #"{"error":{"message":"rejected","code":100}}"#)
        #expect(kind(await outcome(service, publish: rejection, status: nil).0) == "failed")
        #expect(kind(await outcome(service, publish: rejection, status: "PUBLISHED").0) == "posted")
    }
}

/// A service on a virtual clock that drops the publish answer and finishes the post `delay` seconds
/// later: slow, but it does go out.
final class LateService: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var clock = 0.0
    private var publishedAt = Double.infinity
    let delay: Double

    init(delay: Double) { self.delay = delay }

    func advance(_ d: Duration) { lock.withLock { clock += d / .seconds(1) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body: String = try lock.withLock {
            if request.httpMethod == "POST" {
                guard request.url!.path.hasSuffix("_publish") else { return #"{"id":"c1"}"# }
                publishedAt = clock + delay
                throw URLError(.networkConnectionLost)
            }
            let status = clock >= publishedAt ? "PUBLISHED" : "FINISHED"
            return #"{"status":"\#(status)","status_code":"\#(status)"}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct LatePublishTests {
    /// With the polling the app really uses, a post that goes out within 25 s is never "failed".
    @Test(arguments: [Service.threads, .instagram])
    func aLatePostIsNotReportedAsFailed(service: Service) async {
        var wrong = 0
        for delay in stride(from: 0.0, through: 25, by: 0.5) {
            let late = LateService(delay: delay)
            var polling = service == .threads ? ThreadsPublisher.defaultPolling : ContainerPolling()
            polling.sleep = { late.advance($0) }
            let publisher: Publisher = service == .threads
                ? ThreadsPublisher(userID: "U", accessToken: "t", transport: late, polling: polling)
                : InstagramPublisher(userID: "U", accessToken: "t", transport: late, polling: polling)
            let draft = PostDraft(text: "hi", imageURL: URL(string: "https://e.com/a.jpg"), targets: [service])
            let result = await CrossPoster().post(draft, using: [publisher])[service]!
            if case .posted = result {} else { wrong += 1 }
        }
        #expect(wrong == 0)
    }
}
