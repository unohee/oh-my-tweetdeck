import Foundation
import Testing
@testable import OhMyTweetDeckCore

private final class Counter: @unchecked Sendable { var values: [Int] = [] }

@Suite struct DraftKeepingTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("draft-\(UUID().uuidString)")
    var file: URL { folder.appendingPathComponent("draft.json") }
    var store: DraftStore { DraftStore(folder: folder) }

    func picture(_ name: String = "photo 사진.png", _ bytes: String = "pixels") throws -> URL {
        let dir = folder.appendingPathComponent("elsewhere/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: dir.appendingPathComponent(name))
        return dir.appendingPathComponent(name)
    }

    func copies() -> [String] {
        (FileManager.default.subpaths(atPath: folder.appendingPathComponent("draft-picture").path) ?? []).filter { $0.contains("/") }
    }

    func write(_ json: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
    }

    /// A session in the middle of sending to `targets`, with the posts to `left` on their way.
    func sending(_ targets: Set<Service>, left: Set<Service>) -> CrossPostSession {
        var s = CrossPostSession(targets: targets)
        _ = s.begin()
        for service in left { s.willPublish(to: service) }
        return s
    }

    // MARK: What is written comes back

    @Test(arguments: [
        "hello", "오늘 배포했습니다\n\n둘째 줄", "👩‍💻🚀🇰🇷 ❤️‍🔥", "e\u{301} \u{e9}", "\"quoted\" \\n {json: [1,2]}",
        "  \n\t ", "a\u{0}b\u{7f}\u{200b}\u{feff}\u{2028}", "مرحبا", "https://e.com/a?b=1&c=2",
    ])
    func textComesBackByteForByte(text: String) throws {
        try store.save(SavedDraft(text: text, imageAddress: " https://e.com/p.jpg?x=\"1\"\n"))
        let back = try #require(store.load())
        #expect(Array(back.text.unicodeScalars) == Array(text.unicodeScalars))
        #expect(back.imageAddress == " https://e.com/p.jpg?x=\"1\"\n")
        #expect(back.attachment == nil)
        #expect(back.session == CrossPostSession())
    }

    @Test func aPictureWithoutTextComesBackAfterItsOriginalIsGone() throws {
        let original = try picture()
        try store.save(SavedDraft(attachment: original))
        try FileManager.default.removeItem(at: original)
        let back = try #require(store.load()?.attachment)
        #expect(back.lastPathComponent == "photo 사진.png")
        #expect(try Data(contentsOf: back) == Data("pixels".utf8))
    }

    @Test(arguments: ["no-extension", ".hidden.png", "a:b 100%.jpg"])
    func anyFileNameIsKept(name: String) throws {
        try store.save(SavedDraft(attachment: try picture(name)))
        #expect(store.load()?.attachment?.lastPathComponent == name)
    }

    @Test func aRestoredPictureSurvivesTheNextLaunchesToo() throws {
        try store.save(SavedDraft(text: "1", attachment: try picture()))
        for text in ["2", "3"] {
            let next = store
            var draft = try #require(next.load())
            draft.text = text
            try next.save(draft)
        }
        let back = try #require(store.load())
        #expect(back.text == "3")
        #expect(try Data(contentsOf: #require(back.attachment)) == Data("pixels".utf8))
        #expect(copies().count == 1)
    }

    @Test func anotherOrAnEditedPictureReplacesTheCopy() throws {
        let kept = store, first = try picture("a.png", "first")
        try kept.save(SavedDraft(attachment: first))
        try Data("first, cropped".utf8).write(to: first)
        try kept.save(SavedDraft(attachment: first))
        #expect(try Data(contentsOf: #require(store.load()?.attachment)) == Data("first, cropped".utf8))
        try kept.save(SavedDraft(attachment: try picture("a.png", "second")))
        #expect(try Data(contentsOf: #require(store.load()?.attachment)) == Data("second".utf8))
        #expect(copies().count == 1)
        try kept.save(SavedDraft(text: "no picture now"))
        #expect(store.load()?.attachment == nil)
        #expect(copies().isEmpty)
    }

    /// A post that silently went out without its picture would be worse than a picture that fails.
    @Test func aPictureThatCannotBeCopiedOrFoundStaysOnTheDraft() throws {
        let missing = folder.appendingPathComponent("never there.png")
        try store.save(SavedDraft(text: "t", attachment: missing))
        #expect(store.load()?.attachment?.path == missing.path)

        let original = try picture()
        try store.save(SavedDraft(text: "t", attachment: original))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("draft-picture"))
        #expect(store.load()?.attachment?.path == original.path)
    }

    // MARK: A retry after the app went away

    @Test func aSendThatWasCutOffMayBeOutAndIsLeftOutOfTheRetry() throws {
        try store.save(SavedDraft(text: "t", session: sending([.x, .threads], left: [.x, .threads])))
        var back = try #require(store.load()).session
        #expect(back.delivered == [.x, .threads])
        #expect(back.outcomes[.x] == .unconfirmed("May have been posted. Check X before sending it again"))
        #expect(!back.isPosting)
        let retry = back.begin()
        #expect(retry.isEmpty)
        back.toggle(.threads)
        let picked = back.begin()
        #expect(picked == [.threads])
    }

    @Test func aSendCutOffBeforeItCouldBePublicIsSentAgain() throws {
        var s = sending([.x, .threads, .instagram], left: [.x])
        _ = s.finish(.x, .posted(nil))
        try store.save(SavedDraft(text: "t", session: s))
        var back = try #require(store.load()).session
        #expect(back.outcomes == [.x: .posted(nil)])
        let retry = back.begin()
        #expect(retry == [.threads, .instagram])
    }

    /// The record must be on disk before the publish request, and no earlier than that: preparing a
    /// picture takes a service seconds in which the post is certainly not out.
    @Test(arguments: [Service.threads, .instagram])
    func theRecordIsMadeRightBeforeThePublishRequest(service: Service) async throws {
        let transport = ScriptedTransport([(200, #"{"id":"c1"}"#), (200, #"{"status":"IN_PROGRESS","status_code":"IN_PROGRESS"}"#),
                                           (200, #"{"status":"FINISHED","status_code":"FINISHED"}"#), (200, #"{"id":"p1"}"#)])
        let publisher: Publisher = service == .threads
            ? ThreadsPublisher(userID: "1", accessToken: "t", transport: transport, polling: noSleep)
            : InstagramPublisher(userID: "1", accessToken: "t", transport: transport, polling: noSleep)
        let sentBefore = Counter()
        let results = await CrossPoster().post(
            PostDraft(text: "t", imageURL: URL(string: "https://e.com/p.jpg"), targets: [service]), using: [publisher]) { asked in
                #expect(asked == service)
                sentBefore.values.append(transport.requests.count)
            }
        guard case .posted = results[service] else { Issue.record("\(results)"); return }
        #expect(sentBefore.values == [3])
        #expect(transport.requests.count == 4)
        #expect(transport.requests[3].url?.lastPathComponent.hasSuffix("publish") == true)
    }

    @Test func aFailedServiceKeepsItsReasonAndIsRetriedAlone() throws {
        var s = sending([.x, .threads, .instagram], left: [.x, .threads, .instagram])
        _ = s.finish(.x, .unconfirmed("closed"))
        _ = s.finish(.threads, .posted("17900"))
        _ = s.finish(.instagram, .failed("(#100) \"Invalid\"\nparameter"))
        try store.save(SavedDraft(text: "t", session: s))
        var back = try #require(store.load()).session
        #expect(back == s)
        let retry = back.begin()
        #expect(retry == [.instagram])
        back.willPublish(to: .instagram)
        try store.save(SavedDraft(text: "edited", session: back))
        #expect(store.load()?.session.targets == [])
    }

    @Test func theChoiceOfServicesComesBack() throws {
        var s = sending([.x, .threads], left: [.x, .threads])
        _ = s.finish(.x, .posted("1"))
        _ = s.finish(.threads, .failed("down"))
        s.toggle(.x)
        s.toggle(.threads)
        try store.save(SavedDraft(text: "t", session: s))
        let back = try #require(store.load()).session
        #expect(back.targets == [.x])
        #expect(back.delivered.isEmpty)
    }

    @Test func aNewDraftDoesNotInheritTheResultOfThePostBefore() throws {
        var s = sending([.x], left: [.x])
        let finished = s.finish(.x, .posted("1"))
        #expect(finished)
        try store.save(SavedDraft(text: "the next post", session: s))
        #expect(store.load()?.session == CrossPostSession(targets: [.x]))
    }

    /// Every way a round can stand when the app goes away, for every service.
    @Test func noStandOfARoundSendsTwiceOrSkipsInSilence() throws {
        enum Stand: CaseIterable { case off, waiting, left, posted, unconfirmed, failed }
        for x in Stand.allCases { for threads in Stand.allCases { for instagram in Stand.allCases {
            let stands: [Service: Stand] = [.x: x, .threads: threads, .instagram: instagram]
            var s = sending(Set(stands.filter { $0.value != .off }.keys), left: Set(stands.filter { $0.value != .waiting }.keys))
            var finished = false
            for (service, stand) in stands {
                switch stand {
                case .off, .waiting, .left: break
                case .posted: finished = s.finish(service, .posted(nil)) || finished
                case .unconfirmed: finished = s.finish(service, .unconfirmed("?")) || finished
                case .failed: finished = s.finish(service, .failed("no")) || finished
                }
            }
            if finished { continue }
            try store.save(SavedDraft(text: "t", session: s))
            let back = try #require(store.load()).session
            for (service, stand) in stands {
                #expect(back.targets.contains(service) == [.waiting, .failed].contains(stand), "\(stands)")
                #expect(back.delivered.contains(service) == [.left, .posted, .unconfirmed].contains(stand), "\(stands)")
                #expect((back.outcomes[service] == nil) == [.off, .waiting].contains(stand), "\(stands)")
            }
        } } }
    }

    // MARK: Nothing is left behind

    @Test func anEmptiedDraftLeavesNoFileAndNoPicture() throws {
        let kept = store
        try kept.save(SavedDraft(text: "t", attachment: try picture()))
        #expect(copies().count == 1)
        try kept.save(SavedDraft())
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(copies().isEmpty)
        try kept.save(SavedDraft())
    }

    @Test func thePictureOfAForgottenDraftGoesWhenTheAppQuits() throws {
        let kept = store
        try kept.save(SavedDraft(attachment: try picture()))
        try kept.clear()
        kept.removeUnusedPictures()
        #expect(copies().isEmpty)
    }

    @Test func onlyThePersonCanReadTheFiles() throws {
        try store.save(SavedDraft(text: "t", attachment: try picture()))
        let picture = try #require(store.load()?.attachment)
        for path in [file.path, picture.path] {
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        }
    }

    struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: request.url!])
        }
    }

    /// S3 repeats the access key id in the body of a signature error.
    @Test func noStorageKeyReachesTheFile() async throws {
        let config = ObjectStorageConfig(
            endpoint: URL(string: "https://s3.e.com")!, region: "auto", bucket: "b", accessKeyID: "AKIAEXAMPLEKEYID",
            secretAccessKey: "SECRET-KEY", publicBaseURL: URL(string: "https://img.e.com")!)
        let refusal = ScriptedTransport([(403, "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Error><Code>SignatureDoesNotMatch</Code><Message>The request signature we calculated does not match the signature you provided.</Message><AWSAccessKeyId>AKIAEXAMPLEKEYID</AWSAccessKeyId>")])
        for transport in [Offline(), refusal] as [HTTPTransport] {
            var s = sending([.threads], left: [])
            do {
                _ = try await ObjectStorageUploader(config: config, transport: transport).upload(Data(), key: "a.jpg", contentType: "image/jpeg")
                Issue.record("the upload should fail")
            } catch { _ = s.finish(.threads, .failed("\(error)")) }
            try store.save(SavedDraft(text: "t", session: s))
            let written = try String(contentsOf: file, encoding: .utf8)
            #expect(written.contains("\"failed\""))
            #expect(!written.contains("AKIAEXAMPLEKEYID"))
            #expect(!written.contains("SECRET-KEY"))
        }
    }

    @Test func noTokenReachesTheFile() async throws {
        let refusal = ScriptedTransport([(400, #"{"error":{"message":"Invalid OAuth access token","code":190}}"#)])
        for transport in [Offline(), refusal] as [HTTPTransport] {
            var s = sending([.threads], left: [.threads])
            let results = await CrossPoster().post(
                PostDraft(text: "t", targets: [.threads]),
                using: [ThreadsPublisher(userID: "1", accessToken: "SECRET-TOKEN", transport: transport, polling: noSleep)])
            for (service, outcome) in results { _ = s.finish(service, .init(outcome)) }
            try store.save(SavedDraft(text: "t", session: s))
            let written = try String(contentsOf: file, encoding: .utf8)
            #expect(written.contains("\"failed\""))
            #expect(!written.contains("SECRET-TOKEN"))
        }
    }

    // MARK: A file that is not as written

    @Test(arguments: ["", "{", "[]", "null", "42", "{}", #"{"text":5,"targets":{}}"#, "\u{0}\u{0}\u{0}"])
    func aFileWithoutADraftGivesNone(json: String) throws {
        try write(json)
        #expect(store.load() == nil)
    }

    @Test func anUnknownServiceOrResultIsSurvived() throws {
        try write(#"{"text":"t","targets":["x","bluesky","youtube",7],"results":{"threads":{"state":"queued"},"instagram":3,"bluesky":{"state":"posted"}}}"#)
        let back = try #require(store.load()).session
        #expect(back.targets == [.x])
        #expect(back.delivered == [.threads, .instagram])
        #expect(back.outcomes.keys.sorted { $0.rawValue < $1.rawValue } == [.instagram, .threads])
    }

    /// Cut anywhere, the file never offers to send to a service that has the post.
    @Test func aTruncatedFileNeverSendsTwice() throws {
        var s = sending([.x, .threads, .instagram], left: [.x, .threads, .instagram])
        _ = s.finish(.x, .posted("1"))
        _ = s.finish(.threads, .unconfirmed("?"))
        _ = s.finish(.instagram, .failed("no"))
        try store.save(SavedDraft(text: "t", imageAddress: "https://e.com/p.jpg", session: s))
        let whole = try Data(contentsOf: file)
        for length in 0..<whole.count {
            try whole.prefix(length).write(to: file)
            #expect(store.load()?.session.targets.isSubset(of: [.instagram]) ?? true, "cut at \(length)")
        }
    }

    @Test func aFolderThatCannotBeWrittenIsReported() throws {
        try Data().write(to: folder)
        #expect(throws: (any Error).self) { try store.save(SavedDraft(text: "t")) }
    }
}
