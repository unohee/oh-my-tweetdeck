import Foundation
import Testing
@testable import OhMyTweetDeckCore

@Suite struct AccountSettingsTests {
    static let r2 = "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com"
    static let aws = "https://s3.us-west-2.amazonaws.com"

    func storage(_ endpoint: String = r2, bucket: String = "pics", region: String = "", id: String = "AK", publicURL: String = "https://pub-1.r2.dev") -> AccountSetup<ObjectStorageConfig> {
        let typed: [CredentialKey: String] = [.storageEndpoint: endpoint, .storageBucket: bucket, .storageRegion: region, .storageAccessKeyID: id,
                                              .storageSecretAccessKey: "SK", .storagePublicBaseURL: publicURL]
        return AccountSettings { typed[$0] }.storage
    }

    func ai(_ kind: AIProvider.Kind, _ base: String?, key: String? = nil, model: String? = "m") -> AccountSetup<AIProvider> {
        let typed: [CredentialKey: String?] = [.aiProvider: kind.rawValue, .aiBaseURL: base, .aiAPIKey: key, .aiModel: model]
        return AccountSettings { typed[$0] ?? nil }.ai
    }

    func threads(_ id: String?, _ token: String?) -> AccountSetup<GraphAccount> {
        let typed: [CredentialKey: String?] = [.threadsUserID: id, .threadsAccessToken: token]
        return AccountSettings { typed[$0] ?? nil }.threads
    }

    /// Where a picture goes and where it is read, as `PUT address` and `address`.
    func upload(_ setup: AccountSetup<ObjectStorageConfig>) async throws -> (put: String, read: String, region: String) {
        let transport = ScriptedTransport([(200, "")])
        let read = try await ObjectStorageUploader(config: #require(setup.value, "\(setup.problem ?? "empty")"), transport: transport).upload(Data(), key: "a.jpg", contentType: "image/jpeg")
        let request = try #require(transport.requests.first), signed = try #require(request.value(forHTTPHeaderField: "Authorization"))
        return (request.url!.absoluteString, read.absoluteString, String(signed.split(separator: "/")[2]))
    }

    // MARK: Addresses

    @Test(arguments: [r2, r2 + "/", String(r2.dropFirst(8)), "https:/" + r2.dropFirst(8), "https:" + r2.dropFirst(8), "https:///" + r2.dropFirst(8), "HTTPS://" + r2.dropFirst(8),
                      "\"\(r2)\"", "<\(r2)>", " “\(r2)”\n", "\u{200B}\(r2)\u{FEFF}"])
    func endpointIsUnderstood(typed: String) async throws {
        #expect(try await upload(storage(typed)).put == Self.r2 + "/pics/a.jpg")
    }

    @Test(arguments: ["pub-1.r2.dev", "pub-1.r2.dev/", "https://pub-1.r2.dev//", "https:/pub-1.r2.dev", "Https://pub-1.r2.dev", "'pub-1.r2.dev'"])
    func publicURLIsUnderstood(typed: String) async throws {
        #expect(try await upload(storage(publicURL: typed)).read == "https://pub-1.r2.dev/a.jpg")
    }

    @Test(arguments: [
        ("https://", "has no server name"), ("http://e.com", "must start with https://"), ("ftp://e.com", "must start with https://"),
        ("https://<account>.r2.cloudflarestorage.com", "is not a web address"), ("my files", "is not a web address"), ("https://e..com", "is not a web address"),
        ("https://e.com:99999", "is not a web address"), ("https://e.com?a=1", "must be an address without ?, # or a user name"), ("https://u:p@e.com", "must be an address without ?, # or a user name"),
    ])
    func addressThatCannotBeUsedIsNamed(typed: String, why: String) {
        #expect(storage(typed).problem == "Endpoint \(why)")
        #expect(storage(publicURL: typed).problem == "Public URL \(why)")
    }

    @Test func addressesThatAreSwappedOrPrivateAreNamed() {
        #expect(storage("https://pub-1.r2.dev").problem?.hasPrefix("Endpoint is a public r2.dev address") == true)
        #expect(storage(publicURL: Self.r2 + "/pics").problem?.hasPrefix("Public URL is the S3 API address") == true)
        #expect(storage(publicURL: "https://192.168.0.10").problem?.hasPrefix("Public URL is on a private network") == true)
        #expect(storage(Self.aws, publicURL: Self.aws).problem == "Public URL must be \(Self.aws)/pics")
        #expect(storage("https://s3.e.com:9000", publicURL: "https://s3.e.com:9000").problem == "Public URL must be https://s3.e.com:9000/pics")
    }

    // MARK: Buckets

    @Test(arguments: [
        (aws + "/pics", "pics"), (aws + "/pics/", "pics"), (aws + "/pics/pics", "pics"), ("https://pics.s3.us-west-2.amazonaws.com", "pics"),
        ("https://pics.s3.us-west-2.amazonaws.com/pics", "pics"), (aws, "pics/"), (aws, "/pics"), (aws, "s3://pics/"), (aws, "\"pics\""),
    ])
    func bucketTypedTwiceCountsOnce(endpoint: String, bucket: String) async throws {
        let sent = try await upload(storage(endpoint, bucket: bucket, publicURL: "https://pics.s3.us-west-2.amazonaws.com"))
        #expect(sent.put == Self.aws + "/pics/a.jpg")
        #expect(sent.read == "https://pics.s3.us-west-2.amazonaws.com/a.jpg")
    }

    @Test func bucketTypedTwiceCountsOnceWhereThePublicURLShowsIt() async throws {
        #expect(try await upload(storage("https://minio.e.com:9000/pics", publicURL: "https://minio.e.com:9000/pics")).put == "https://minio.e.com:9000/pics/a.jpg")
        #expect(try await upload(storage("https://a.storage.supabase.co/storage/v1/s3/s3", bucket: "s3")).put == "https://a.storage.supabase.co/storage/v1/s3/s3/a.jpg")
    }

    /// The name is a bucket's second spelling only where the service's own host names are known.
    @Test(arguments: [
        ("https://pics.e.com", "pics"), ("https://pics-store.e.com", "pics"), ("https://storage.googleapis.com", "storage"),
        ("https://a.storage.supabase.co/storage/v1/s3", "s3"), ("https://a.storage.supabase.co/storage/v1/s3", "pics"),
        ("https://gateway.e.com/pics", "pics"),
    ])
    func nameInTheServersOwnAddressStays(endpoint: String, bucket: String) async throws {
        #expect(try await upload(storage(endpoint, bucket: bucket)).put == "\(endpoint)/\(bucket)/a.jpg")
    }

    /// Here the picture lies in a folder named like the bucket, and the Public URL leads there.
    @Test(arguments: [
        (aws + "/pics", "https://pics.s3.us-west-2.amazonaws.com/pics"), (aws + "/pics", "https://cdn.e.com/pics"),
        ("https://pics.s3.us-west-2.amazonaws.com", aws + "/pics/pics"),
    ])
    func settingsThatMakeUpForTheSecondBucketStay(endpoint: String, publicURL: String) async throws {
        #expect(try await upload(storage(endpoint, publicURL: publicURL)).put == endpoint + "/pics/a.jpg")
    }

    @Test func folderAfterTheBucketNeedsAPublicURLThatShowsIt() async throws {
        #expect(storage(bucket: "pics/site").problem == "Bucket must be pics alone, without a folder")
        #expect(try await upload(storage(bucket: "pics/site", publicURL: "https://cdn.e.com/site")).put == Self.r2 + "/pics/site/a.jpg")
        #expect(storage(bucket: "my pics").problem == "Bucket must be the bucket's name alone")
    }

    // MARK: Region

    @Test(arguments: [
        (aws, "", "us-west-2"), (aws, "auto", "us-west-2"), (aws, "eu-west-1", "us-west-2"), ("https://s3.dualstack.eu-west-1.amazonaws.com", "", "eu-west-1"),
        ("https://s3.amazonaws.com", "auto", "us-east-1"), ("https://s3.amazonaws.com", "eu-west-1", "eu-west-1"), (r2, "", "auto"), (r2, "WNAM", "auto"),
        ("https://s3.us-west-004.backblazeb2.com", "", "us-west-004"), ("https://nyc3.digitaloceanspaces.com", "us-east-1", "us-east-1"),
        ("https://minio.e.com", "", "auto"), ("https://minio.e.com", "home", "home"),
    ])
    func uploadIsSignedForTheRegionOfItsServer(endpoint: String, typed: String, region: String) async throws {
        #expect(try await upload(storage(endpoint, region: typed)).region == region)
    }

    @Test func globalAmazonAddressTakesTheTypedRegion() async throws {
        #expect(try await upload(storage("https://s3.amazonaws.com", region: "eu-west-1")).put == "https://s3.eu-west-1.amazonaws.com/pics/a.jpg")
    }

    // MARK: Tokens

    @Test(arguments: ["THAAtoken", "THAA\ntoken", "THAA\r\n  token", " THAAtoken\n", "\"THAAtoken\"", "Bearer THAAtoken", "Authorization: Bearer \"THAAtoken\"", "THAA\u{200B}token"])
    func noRequestLeavesWithoutItsToken(typed: String) async throws {
        let store = InMemoryCredentialStore([.threadsUserID: " 42\n", .threadsAccessToken: typed])
        let transport = ScriptedTransport([(200, #"{"id":"c"}"#), (200, #"{"status":"FINISHED"}"#), (200, #"{"id":"p"}"#)])
        let publisher = try #require(store.configuredAPIPublishers(transport: transport).first)
        _ = try await publisher.publish(PostDraft(text: "hi", targets: [.threads]))
        #expect(transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == Array(repeating: "Bearer THAAtoken", count: 3))
        #expect(transport.requests.first?.url?.path == "/v1.0/42/threads")
    }

    @Test func lineBreakInAnAccessKeyDoesNotSendAnUnsignedUpload() async throws {
        let transport = ScriptedTransport([(200, "")])
        _ = try await ObjectStorageUploader(config: #require(storage(id: "AK\nID").value), transport: transport).upload(Data(), key: "a.jpg", contentType: "image/jpeg")
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains("Credential=AKID/") == true)
    }

    @Test func accountThatCannotBeUsedIsNamed() {
        #expect(threads("42", "THAA…").problem == "Access token has a character that cannot be part of it, copy it again")
        #expect(threads("@kim", "t").problem == "User ID must be a number, not a name")
        #expect(threads("me", "t").value == GraphAccount(userID: "me", accessToken: "t"))
        #expect(threads("42", " ").problem == "Access token still empty")
        #expect(threads("", nil).problem == nil && threads("", nil).value == nil)
    }

    // MARK: AI

    @Test(arguments: [
        ("192.168.0.7:1234/v1", "http://192.168.0.7:1234/v1"), ("localhost:11434/v1", "http://localhost:11434/v1"), ("llm.e.com/v1", "https://llm.e.com/v1"),
        ("http://nas.local:8080/v1/", "http://nas.local:8080/v1"), ("https://e.com/v1/chat/completions", "https://e.com/v1"), ("https://api.e.com", "https://api.e.com"),
        ("0.0.0.0:11434/v1", "http://127.0.0.1:11434/v1"), ("[::1]:11434/v1", "http://[::1]:11434/v1"), ("https://e.com/v1?version=2", "https://e.com/v1?version=2"),
        ("http://localhost:11434/v1", "http://localhost:11434/v1"), ("https://openrouter.ai", "https://openrouter.ai"),
    ])
    func aiServerIsUnderstood(typed: String, base: String) {
        #expect(ai(.custom, typed).value?.baseURL.absoluteString == base, "\(ai(.custom, typed))")
    }

    @Test func providersOwnPathIsAdded() {
        #expect(ai(.ollama, "192.168.0.7:11434").value?.baseURL.absoluteString == "http://192.168.0.7:11434/v1")
        #expect(ai(.openRouter, "openrouter.ai", key: "k").value?.baseURL.absoluteString == "https://openrouter.ai/api/v1")
    }

    @Test(arguments: ["http://llm.e.com/v1", "http://100.64.0.1:11434/v1", "http://omt.localhost/v1", "http://127.1/v1"])
    func httpThatMacOSBlocksIsNamed(typed: String) {
        #expect(ai(.custom, typed).problem?.hasPrefix("Base URL must start with https://") == true)
    }

    @Test func aiServerThatIsLeftOutIsNamed() {
        #expect(ai(.custom, nil).problem == "Base URL still empty")
        #expect(ai(.openRouter, nil).problem == "API key still empty")
        #expect(ai(.ollama, nil, model: nil).value == nil && ai(.ollama, AIProvider.Kind.ollama.defaultBaseURL, model: nil).problem == nil)
        #expect(AccountSettings { $0 == .aiProvider ? "openRouter" : nil }.aiServer.value?.baseURL.host == "openrouter.ai")
    }

    // MARK: Crashes

    @Test func requestWithoutAHostIsRefused() async throws {
        var request = URLRequest(url: URL(string: "https:/e.com/a")!)
        #expect(throws: URLError.self) { try SigV4.sign(&request, accessKeyID: "AK", secretAccessKey: "SK", region: "auto") }
    }

    // MARK: Pictures a service cannot fetch

    @Test(arguments: [
        (Service.threads, [(200, #"{"id":"c"}"#), (200, #"{"status":"ERROR","error_message":"NO"}"#)], "NO"),
        (.instagram, [(200, #"{"id":"c"}"#), (200, #"{"status_code":"ERROR"}"#)], "ERROR"),
        (.instagram, [(400, #"{"error":{"message":"NO","code":9004}}"#)], "NO"),
    ])
    func pictureThatCannotBeFetchedIsNamed(service: Service, answers: [(Int, String)], reason: String) async throws {
        let store = InMemoryCredentialStore([.threadsUserID: "1", .threadsAccessToken: "t", .instagramUserID: "2", .instagramAccessToken: "t"])
        func outcome(_ attachment: URL?) async -> String? {
            let draft = PostDraft(text: "hi", imageURL: URL(string: "https://e.com/a.jpg"), attachment: attachment, targets: [service])
            let outcomes = await CrossPoster().post(draft, using: store.configuredAPIPublishers(transport: ScriptedTransport(answers)))
            if case .failed(let why) = outcomes[service] { return why } else { return nil }
        }
        let typed = "Media container failed: \(reason). Check that anyone can open https://e.com/a.jpg"
        #expect(await outcome(nil) == typed)
        #expect(await outcome(URL(fileURLWithPath: "/tmp/a.png")) == typed + " (Public URL in Accounts)")
    }
}
