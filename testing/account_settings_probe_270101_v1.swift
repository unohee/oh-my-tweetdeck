// Created: 2027-01-01
// Purpose: what Accounts calls ready, against services that answer as their documents say. Seeded settings in the
//          notations people type: ready ones must upload to where the Public URL reads and sign for the right region,
//          right ones must be ready, settings that worked before AccountSettings must still work, and no scrap of
//          text may crash the app or send a request without its Authorization header.
// Dependencies: testing/run_core_probe.sh; no network (the transport is scripted)
// Test Status: prints k/N per class and in all; SHOW=1 prints every failing case
import Foundation
import OhMyTweetDeckCore
setvbuf(stdout, nil, _IONBF, 0)

struct Seeded: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
var g = Seeded(s: 32)
func pick<T>(_ a: [T]) -> T { a.randomElement(using: &g)! }
func chars(_ n: Int, _ set: String) -> String { String((0..<n).map { _ in pick(Array(set)) }) }
func coin(_ n: Int = 2) -> Bool { Int.random(in: 0..<n, using: &g) == 0 }

final class Wire: HTTPTransport, @unchecked Sendable {
    var sent: [URLRequest] = []
    let body: String
    init(_ body: String = "") { self.body = body }
    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(r)
        return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

let start = Date()
var tally: [(name: String, good: Int, n: Int)] = []
func count(_ name: String, _ good: Bool, _ why: @autoclosure () -> String) {
    let i = tally.firstIndex { $0.name == name } ?? { tally.append((name, 0, 0)); return tally.count - 1 }()
    tally[i].n += 1; tally[i].good += good ? 1 : 0
    if !good, tally[i].n - tally[i].good <= 3 || ProcessInfo.processInfo.environment["SHOW"] != nil { print("  \(name): \(why())") }
}

// MARK: Storage

/// The service as it is, whatever was typed: path-style host, other host forms with the bucket in front, regions it signs for.
struct World {
    var host: String, path = "", hasBucketHosts = false, regions: Set<String>, bucket: String
    var publicHost: String, publicPath = ""
}
let hexes = "0123456789abcdef"
func world() -> World {
    let bucket = pick(["media", "pics", "omt-images", "my.bucket", "s3", "storage", "a1b"])
    let own = pick(["img.kim.example", "cdn.kim.example", "media.kim.example"])
    switch Int.random(in: 0..<8, using: &g) {
    case 0, 1:
        let region = pick(["us-west-2", "ap-northeast-2", "eu-central-1", "us-gov-west-1", "us-east-1"])
        let host = pick(["s3.\(region)", "s3.\(region)", "s3.dualstack.\(region)", "s3-fips.\(region)"]) + ".amazonaws.com"
        let isPathStyle = coin(3)
        return World(host: host, hasBucketHosts: true, regions: [region], bucket: bucket, publicHost: isPathStyle ? host : coin() ? "\(bucket).s3.\(region).amazonaws.com" : own, publicPath: isPathStyle ? "/" + bucket : "")
    case 2: return World(host: "s3.amazonaws.com", hasBucketHosts: true, regions: ["us-east-1"], bucket: bucket, publicHost: "\(bucket).s3.amazonaws.com")
    case 3, 4: return World(host: chars(32, hexes) + pick(["", ".eu", ".fedramp"]) + ".r2.cloudflarestorage.com", hasBucketHosts: true, regions: ["auto", "us-east-1", ""], bucket: bucket, publicHost: coin() ? "pub-\(chars(32, hexes)).r2.dev" : own)
    case 5:
        let region = pick(["us-west-004", "us-east-005", "eu-central-003"])
        return World(host: "s3.\(region).backblazeb2.com", hasBucketHosts: true, regions: [region], bucket: bucket, publicHost: "\(bucket).s3.\(region).backblazeb2.com")
    case 6: return World(host: chars(20, "abcdefghijk") + ".storage.supabase.co", path: "/storage/v1/s3", regions: ["ap-northeast-2"], bucket: bucket, publicHost: own)
    default:
        let host = pick(["minio.kim.example:9000", "s3.kim.example", "\(bucket).kim2.example"])
        return coin() ? World(host: host, regions: ["auto", "us-east-1"], bucket: bucket, publicHost: host, publicPath: "/" + bucket)
            : World(host: host, regions: ["auto", "us-east-1"], bucket: bucket, publicHost: own, publicPath: pick(["", "/static", "/" + bucket]))
    }
}
/// Right settings for it. Services with one region per host need it typed only before AccountSettings.
func right(_ w: World) -> [CredentialKey: String] {
    [.storageEndpoint: "https://" + w.host + w.path, .storageBucket: w.bucket, .storageRegion: pick(Array(w.regions).sorted()),
     .storageAccessKeyID: chars(20, hexes), .storageSecretAccessKey: chars(40, "abcXYZ019/+="), .storagePublicBaseURL: "https://" + w.publicHost + w.publicPath]
}

/// Whether the picture that was put can be read at the address handed to Threads.
func arrives(_ put: URLRequest, at read: URL, in w: World) -> String? {
    func split(_ u: String) -> (host: String, path: String) {
        let rest = u.dropFirst("https://".count), end = rest.firstIndex(of: "/") ?? rest.endIndex
        return (rest[..<end].lowercased(), String(rest[end...]))
    }
    guard let authorization = put.value(forHTTPHeaderField: "Authorization") else { return "no Authorization header" }
    guard w.regions.contains(where: { authorization.contains("/\($0)/s3/aws4_request") }) else { return "signed for another region: \(authorization.prefix(70))" }
    guard put.url!.scheme == "https", read.scheme == "https" else { return "not https" }
    let (host, path) = split(put.url!.absoluteString), (readHost, readPath) = split(read.absoluteString)
    /// "bucket/key" for an address of the service, by its host and path as the documents say.
    func object(_ host: String, _ path: String) -> String? {
        if w.hasBucketHosts, host == "\(w.bucket).\(w.host)" || w.publicHost.hasPrefix(w.bucket + ".s3") && host == w.publicHost { return w.bucket + path }
        let known = [w.host, w.host.replacingOccurrences(of: "dualstack.", with: "").replacingOccurrences(of: "-fips", with: "")]
        return known.contains(host) && path.hasPrefix(w.path + "/") ? String(path.dropFirst(w.path.count + 1)) : nil
    }
    let stored = object(host, path), isOwn = object(readHost, w.path + "/") == nil
    let shown = isOwn ? (readHost == w.publicHost && readPath.hasPrefix(w.publicPath + "/") ? w.bucket + readPath.dropFirst(w.publicPath.count) : nil) : object(readHost, readPath)
    guard !readHost.hasSuffix(".r2.cloudflarestorage.com") else { return "R2's API shows nothing without a signature" }
    guard let stored, stored.hasPrefix(w.bucket + "/"), stored == shown else { return "uploaded to \(put.url!), read at \(read)" }
    return nil
}
func upload(_ c: ObjectStorageConfig, in w: World) async -> String? {
    let wire = Wire()
    do {
        let read = try await ObjectStorageUploader(config: c, transport: wire).upload(Data("x".utf8), key: "omt/2027/01/a.jpg", contentType: "image/jpeg")
        return arrives(wire.sent[0], at: read, in: w)
    } catch { return "\(error)" }
}
/// How the app read the settings in 0.2.0.
func before(_ s: [CredentialKey: String]) -> ObjectStorageConfig? {
    let s = s.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
    guard let endpoint = s[.storageEndpoint].flatMap(URL.init(string:)), endpoint.scheme == "https", endpoint.host?.isEmpty == false, let bucket = s[.storageBucket],
          let id = s[.storageAccessKeyID], let secret = s[.storageSecretAccessKey], let base = s[.storagePublicBaseURL].flatMap(URL.init(string:)), base.scheme == "https" else { return nil }
    return ObjectStorageConfig(endpoint: endpoint, region: s[.storageRegion] ?? "auto", bucket: bucket, accessKeyID: id, secretAccessKey: secret, publicBaseURL: base)
}

typealias Change = (inout [CredentialKey: String], World) -> Void
func scheme(_ key: CredentialKey, _ text: @escaping (String) -> String) -> Change { { s, _ in s[key] = text(s[key]!.replacingOccurrences(of: #"^(?i)\s*https:/+\s*"#, with: "", options: .regularExpression)) } }
let changes: [(String, Change)] = [
    ("endpoint without scheme", scheme(.storageEndpoint) { $0 }), ("public URL without scheme", scheme(.storagePublicBaseURL) { $0 }),
    ("one slash after https:", scheme(pick([.storageEndpoint, .storagePublicBaseURL])) { "https:/" + $0 }),
    ("scheme in capitals", scheme(.storagePublicBaseURL) { "HTTPS://" + $0 }),
    ("slashes at the end", { s, _ in s[.storageEndpoint]! += pick(["/", "//"]); s[.storagePublicBaseURL]! += pick(["/", "//"]) }),
    ("line break in a key", { s, _ in let k: CredentialKey = coin() ? .storageAccessKeyID : .storageSecretAccessKey; s[k]!.insert("\n", at: s[k]!.index(s[k]!.startIndex, offsetBy: 9)) }),
    ("bucket at the end of the endpoint", { s, w in s[.storageEndpoint]! += "/" + w.bucket }),
    ("bucket in the endpoint's host", { s, w in if w.hasBucketHosts { s[.storageEndpoint] = "https://\(w.bucket).\(w.host)" } }),
    ("bucket with slashes", { s, w in s[.storageBucket] = pick(["/\(w.bucket)", "\(w.bucket)/", "s3://\(w.bucket)", "s3://\(w.bucket)/"]) }),
    ("region left empty", { s, w in if !w.host.contains("supabase") { s[.storageRegion] = pick(["", "auto"]) } }),
    ("global address of AWS", { s, w in if w.host.hasPrefix("s3.us-west-2.amazonaws") { s[.storageEndpoint] = "https://s3.amazonaws.com"; s[.storageRegion] = "us-west-2" } }),
    ("host in capitals", { s, _ in s[.storageEndpoint] = s[.storageEndpoint]!.replacingOccurrences(of: ".com", with: ".COM") }),
    ("quotes", { s, _ in for k in s.keys.sorted(by: { $0.rawValue < $1.rawValue }) where coin() { s[k] = "\"" + s[k]! + "\"" } }),
    ("invisible characters", { s, _ in for k in s.keys.sorted(by: { $0.rawValue < $1.rawValue }) where coin() { s[k] = pick(["\u{200B}", "\u{FEFF}", "\u{A0}"]) + s[k]! + pick(["\u{200B}", "\r\n"]) } }),
]
func show(_ s: [CredentialKey: String]) -> String { [.storageEndpoint, .storageBucket, .storageRegion, .storagePublicBaseURL].map { s[$0, default: ""].debugDescription }.joined(separator: " ") }

for _ in 0..<4000 {
    let w = world(), s = right(w), setup = AccountSettings { s[$0] }.storage
    let wrong = if let c = setup.value { await upload(c, in: w) } else { setup.problem ?? "empty" }
    count("right storage settings", wrong == nil, "\(show(s)): \(wrong!)")
}
var sentRightBefore = 0
for _ in 0..<12000 {
    let w = world(); var s = right(w); let some = Set((0..<Int.random(in: 1...3, using: &g)).map { _ in changes.indices.randomElement(using: &g)! }).sorted().map { changes[$0] }
    for c in some { c.1(&s, w) }
    let setup = AccountSettings { s[$0] }.storage
    if let old = before(s), await upload(old, in: w) == nil { sentRightBefore += 1 }
    guard let c = setup.value else {
        count("storage in other notations is understood", false, "\(some.map(\.0)) \(show(s)): \(setup.problem ?? "empty")"); continue
    }
    let wrong = await upload(c, in: w)
    if wrong != nil, w.host.contains(".example"), AccountSettings({ s[$0] }).storage.value?.endpoint.path.hasSuffix("/" + w.bucket) == true {
        // Only the server of the Public URL knows whether its path names the bucket or a folder in it.
        let refusing = Wire(#"{"id":"1","status":"ERROR"}"#), draft = PostDraft(text: "hi", imageURL: c.publicBaseURL, attachment: URL(fileURLWithPath: "/a.png"), targets: [.threads])
        let outcome = await CrossPoster().post(draft, using: InMemoryCredentialStore([.threadsUserID: "1", .threadsAccessToken: "t"]).configuredAPIPublishers(transport: refusing))
        count("bucket twice where nobody can tell, named once the post failed", "\(outcome)".contains("(Public URL in Accounts)"), "\(show(s)): \(wrong!)")
    } else { count("storage in other notations is understood", wrong == nil, "\(some.map(\.0)) \(show(s)): \(wrong!)") }
}
print("  0.2.0 sent \(sentRightBefore) of these 12000 to the right place")
// Whatever worked in 0.2.0 works now: bucket and public URL in every combination, sensible or not.
for _ in 0..<20000 {
    var w = world(); w.publicPath = pick(["", "/" + w.bucket, "/\(w.bucket)/\(w.bucket)", "/static"])
    if coin(4) { w.publicHost = coin() ? w.host : "\(w.bucket).\(w.host)" }
    var s = right(w); let b = w.bucket
    s[.storageEndpoint] = pick(["https://\(w.host)\(w.path)", "https://\(w.host)\(w.path)/\(b)", "https://\(b).\(w.host)\(w.path)", "https://\(b).\(w.host)\(w.path)/\(b)"])
    s[.storageBucket] = pick([b, b, b + "/site", b + "/" + b])
    s[.storagePublicBaseURL] = "https://" + w.publicHost + w.publicPath + pick(["", "", "/\(b)", "/site", "/\(b)/\(b)"])
    if coin(5) {  // a gateway whose own path happens to be the bucket's name
        w = World(host: pick(["gw.kim.example", "gw.kim.example:8443"]), path: "/" + b, regions: ["auto"], bucket: b, publicHost: pick(["img.kim.example", "gw.kim.example"]), publicPath: pick(["", "/static"]))
        if w.publicHost == w.host { w.publicPath = "/\(b)/\(b)" }
        s = right(w)
    }
    // Here the public address is the bucket's root wherever it lies, so what counts is what follows it.
    let real = w
    func works(_ c: ObjectStorageConfig) async -> String? {
        let wire = Wire()
        guard let read = try? await ObjectStorageUploader(config: c, transport: wire).upload(Data(), key: "omt/a.jpg", contentType: "image/jpeg") else { return "no upload" }
        return arrives(wire.sent[0], at: read, in: real)
    }
    guard let old = before(s), await works(old) == nil else { continue }
    let setup = AccountSettings { s[$0] }.storage
    let wrong = if let c = setup.value { await works(c) } else { setup.problem }
    count("storage that worked in 0.2.0", wrong == nil, "\(show(s)): \(wrong!)")
}

// MARK: Accounts
print("  storage took \(Int(-start.timeIntervalSinceNow)) s")

let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
for i in 0..<6000 {
    let token = pick(["THAA", "IGAA"]) + chars(150, letters), id = chars(17, "123456789")
    var typed = token
    for _ in 0..<Int.random(in: 0...3, using: &g) {
        switch Int.random(in: 0..<5, using: &g) {
        case 0: typed.insert(contentsOf: pick(["\n", "\r\n", "\n  ", "\u{200B}", "\u{2028}", "\t"]), at: typed.index(typed.startIndex, offsetBy: Int.random(in: 30..<140, using: &g)))
        case 1: typed = "Bearer " + typed
        case 2: typed = pick(["\"", "'"]).first.map { "\($0)\(typed)\($0)" }!
        case 3: typed = " " + typed + "\n"
        default: break
        }
    }
    let isBroken = i % 10 == 0
    if isBroken { typed = typed.prefix(20) + pick(["…", "•••", "한"]) }
    let store = InMemoryCredentialStore([.threadsUserID: pick(["", " "]) + id, .threadsAccessToken: typed]), wire = Wire(#"{"id":"1","status":"FINISHED","status_code":"FINISHED"}"#)
    let publishers = store.configuredAPIPublishers(transport: wire)
    for p in publishers { _ = try? await p.publish(PostDraft(text: "hi", targets: [.threads])) }
    let headers = Set(wire.sent.map { $0.value(forHTTPHeaderField: "Authorization") ?? "none" })
    if isBroken { count("token that is not whole is named", publishers.isEmpty && store.accounts.threads.problem?.contains("Access token") == true, typed.debugDescription) }
    else { count("token arrives as it is", headers == ["Bearer " + token], "\(typed.prefix(30).debugDescription) … \(headers.first?.prefix(30) ?? "nothing sent")") }
}

// MARK: AI

for _ in 0..<3000 {
    let isLocal = coin(), host = isLocal ? pick(["localhost:11434", "127.0.0.1:1234", "192.168.0.7:8080", "10.1.2.3", "studio.local:1234", "nas:8000", "[::1]:11434"]) : pick(["llm.kim.example", "api.groq.example:8443"])
    let path = pick(["/v1", "/api/v1", "/openai/v1"]), kind = pick(["custom", "ollama"]), scheme = isLocal ? "http" : "https"
    var typed = host + path
    if coin() { typed = scheme + "://" + typed } else if coin(4) { typed = scheme.uppercased() + "://" + typed }
    if coin(3) { typed += pick(["/", "/chat/completions", "/chat/completions/"]) }
    if kind == "ollama", path == "/v1", coin(3) { typed = scheme + "://" + host }
    if coin(4) { typed = pick(["<", "\""]) + typed + "x"; typed.removeLast(); typed += typed.hasPrefix("<") ? ">" : "\"" }
    let store = InMemoryCredentialStore([.aiProvider: kind, .aiBaseURL: typed, .aiModel: "m\n"]), wire = Wire(#"{"choices":[{"message":{"content":"ok"}}]}"#)
    if let p = store.aiProvider { _ = try? await DraftAssistant(provider: p, transport: wire).rewrite("hi", .polish, limit: nil) }
    let url = wire.sent.first?.url?.absoluteString
    count("AI address reaches its server", url == "\(scheme)://\(host)\(path)/chat/completions", "\(kind) \(typed.debugDescription) → \(url ?? store.accounts.ai.problem ?? "nothing")")
}

// MARK: Scraps
print("  accounts and AI took until \(Int(-start.timeIntervalSinceNow)) s")

let scraps = ["https://", "http://", "https:", "://", "/", "//", "?", "#", "@", ":", "[", "]", "<", ">", "%", "%2", "%20", "\\", "\n", "\r\n", "\0", " ", "\u{200B}", "\u{202E}", "é", "한글", "🎉", "..", ".", "-", "a", "b.c", "localhost", "127.0.0.1", "::1", "[::1]", ":99999", ":80", "s3", "s3.amazonaws.com", "s3.us-west-2.amazonaws.com", "r2.dev", "media", "Bearer ", "\"", "“", "me", "42", "ftp://", "javascript:", "user:pass@", "xn--", "e\u{301}"]
for i in 0..<20000 {
    if i % 4000 == 0 { print("  scraps \(i) at \(Int(-start.timeIntervalSinceNow)) s") }
    var s: [CredentialKey: String] = [:]
    for k in CredentialKey.allCases where k != .aiProvider { s[k] = coin(4) ? pick(["https://e.com", "media", "42", "k"]) : (0..<Int.random(in: 0...4, using: &g)).map { _ in pick(scraps) }.joined() }
    s[.aiProvider] = pick(["custom", "ollama", "openRouter", "?"])
    let a = AccountSettings { s[$0] }, wire = Wire(#"{"id":"1","status":"FINISHED","status_code":"FINISHED","choices":[{"message":{"content":"ok"}}]}"#)
    if let c = a.storage.value { _ = try? await ObjectStorageUploader(config: c, transport: wire).upload(Data(), key: "omt/a.jpg", contentType: "image/jpeg") }
    for p in InMemoryCredentialStore(s).configuredAPIPublishers(transport: wire) { _ = try? await p.publish(PostDraft(text: "hi", imageURL: URL(string: "https://e.com/a.jpg"), targets: [p.service])) }
    if let p = a.ai.value { _ = try? await DraftAssistant(provider: p, transport: wire).rewrite("hi", .polish, limit: nil) }
    let needed = (a.storage.value == nil ? 0 : 1) + (a.threads.value == nil ? 0 : 1) + (a.instagram.value == nil ? 0 : 1) + (a.ai.value == nil ? 0 : 1)
    let bad = wire.sent.first { r in
        let header = r.value(forHTTPHeaderField: "Authorization"), isAI = r.url!.path.hasSuffix("/chat/completions")
        return (r.url?.host ?? "").isEmpty || (header == nil && !isAI) || header?.utf8.contains { $0 < 0x20 || $0 > 0x7E } == true
    }
    count("scraps: whatever is ready sends a whole request", bad == nil && wire.sent.count >= needed, "\(s.filter { !$0.value.isEmpty }.map { "\($0.key)=\($0.value.debugDescription)" }.sorted()) → \(bad?.url?.absoluteString ?? "\(wire.sent.count) of \(needed) sent")")
    let problems = [a.storage.problem, a.threads.problem, a.instagram.problem, a.ai.problem]
    let silent = zip([a.storage.value == nil, a.threads.value == nil, a.instagram.value == nil], problems).contains { $0 && ($1?.isEmpty ?? false) }
    count("scraps: what is not ready has a reason", !silent, "\(problems)")
}

for t in tally { print("  \(t.name): \(t.good)/\(t.n)") }
print("account_settings_probe: \(tally.map(\.good).reduce(0, +))/\(tally.map(\.n).reduce(0, +))")
