// Created: 2027-01-01
// Purpose: SIGKILL the app model at any instant, also right after the last keystroke, the last delivery or the
//          emptying, and compare what the next launch has with a ledger of what was typed and what was received
// Dependencies: testing/run_model_probe.sh; fake Graph API and storage (URLProtocol), no network
// Test Status: seed 30, 400 cases; prints k/N per class
import AppKit
import OhMyTweetDeckCore

setvbuf(stdout, nil, _IONBF, 0)
struct G: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }
func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
let classes = ["typing without a pause", "right after every service got it", "right after the draft was emptied",
               "while the picture uploads", "original picture deleted", "any instant of up to 3 sends"]

final class Ledger: @unchecked Sendable {
    let fd: Int32
    init(_ dir: URL) { fd = open(dir.appendingPathComponent("ledger").path, O_WRONLY | O_APPEND | O_CREAT, 0o600) }
    func note(_ line: String) { let d = Array((line + "\n").utf8); _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
}
nonisolated(unsafe) var ledger: Ledger!
nonisolated(unsafe) var hangUpload = false, slow = 0.0

final class Net: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, service = url.host == "graph.threads.com" ? "threads" : "instagram"
        if url.host == "storage.invalid" { ledger.note("UPLOAD"); if hangUpload { return } }
        let publish = request.httpMethod == "POST" && url.lastPathComponent.hasSuffix("publish")
        if publish { ledger.note("GOT \(service)") }
        if slow > 0 { usleep(UInt32(Double.random(in: 0...slow) * 1_000_000)) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"1","status":"FINISHED","status_code":"FINISHED"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor func die() -> Never { kill(getpid(), SIGKILL); while true {} }

@MainActor func launch(_ dir: URL, _ cls: Int, _ id: Int, last: Bool, round: Int) async {
    var g = G(s: UInt64(id * 100 + round))
    func t(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &g) }
    ledger = Ledger(dir); URLProtocol.registerClass(Net.self)
    let m = AppModel(store: ColumnStore(fileURL: dir.appendingPathComponent("columns.json")), credentials: InMemoryCredentialStore([
        .threadsUserID: "1", .threadsAccessToken: "t", .instagramUserID: "2", .instagramAccessToken: "t",
        .storageEndpoint: "https://storage.invalid", .storageBucket: "b", .storageAccessKeyID: "k",
        .storageSecretAccessKey: "s", .storagePublicBaseURL: "https://img.invalid"]))
    func serveX() { if m.pendingXPost != nil { ledger.note("GOT x"); m.finishXPost(.posted(nil)) } }
    func report() {
        let bytes = m.draftAttachment.flatMap { try? Data(contentsOf: $0) }?.count ?? -1
        ledger.note("SEEN \(round) \(bytes) \(m.targets.map(\.rawValue).sorted().joined(separator: ",")) | \(m.draftText)")
    }
    let photo = dir.appendingPathComponent("photo.png")
    if round > 0 {
        if cls == 5, !last, id % 2 == 0 { die() }
        report()
        if last {
            if m.canPost { m.post(); for _ in 0..<400 where m.isPosting { serveX(); await pause(0.01) } }
            report(); exit(0)
        }
    }
    switch cls {
    case 0:
        let end = Date().addingTimeInterval(t(0.1...5))
        while Date() < end { m.draftText += String("abcdefghij 가나다\n".randomElement(using: &g)!); ledger.note("TYPED \(Date().timeIntervalSince1970) \(m.draftText.count)"); await pause(t(0.005...0.08)) }
        ledger.note("DIED \(Date().timeIntervalSince1970) 0")
    case 1, 2:
        m.draftText = "post \(id)"; if id % 2 == 0 { m.draftAttachment = photo } else { m.draftImageURL = "https://img.invalid/a.jpg" }
        await pause(t(0...1.5))
        if cls == 1 { m.post(); while !m.isDraftEmpty { serveX(); await pause(0.001) } } else { m.draftText = ""; m.draftImageURL = ""; m.draftAttachment = nil }
        if id % 3 != 0 { await pause(t(0...0.3)) }
    case 3:
        hangUpload = true
        m.draftText = "post \(id)"; m.draftAttachment = photo; await pause(t(0...1.5)); m.post()
        while ((try? String(contentsOf: dir.appendingPathComponent("ledger"), encoding: .utf8)) ?? "").contains("UPLOAD") == false { await pause(0.005) }
        serveX(); await pause(t(0...0.3))
    case 4:
        m.draftText = id % 2 == 0 ? "" : "post \(id)"; m.draftAttachment = photo; await pause(t(0...0.2))
        try? FileManager.default.removeItem(at: photo); await pause(t(0...1))
    default:
        slow = 0.05
        if round == 0 { m.draftText = "post \(id)"; m.draftAttachment = photo }
        DispatchQueue.global().asyncAfter(deadline: .now() + t(0...0.6)) { kill(getpid(), SIGKILL) }
        if m.canPost { m.post() }
        while true { serveX(); await pause(0.001) }
    }
    die()
}

let args = CommandLine.arguments
if args.count > 5, args[1] == "--launch" {
    Task { @MainActor in await launch(URL(fileURLWithPath: args[2]), Int(args[3])!, Int(args[4])!, last: args[5] == "last", round: Int(args[6])!) }
    RunLoop.main.run()
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("omt-kill-\(UUID().uuidString)")
func png(_ file: URL) {
    let c = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1); c.fill(CGRect(x: 30, y: 30, width: 200, height: 100))
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: file)
}
let pool = OperationQueue(), sizes = [40, 40, 40, 40, 40, 200], total = sizes.reduce(0, +); pool.maxConcurrentOperationCount = 16
for cls in 0..<6 { for n in 0..<sizes[cls] {
    pool.addOperation {
        let dir = root.appendingPathComponent("\(cls)-\(n)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); png(dir.appendingPathComponent("photo.png"))
        let rounds = cls == 5 ? 1 + n % 3 : 1
        for round in 0...rounds {
            let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.standardError = FileHandle.nullDevice
            p.arguments = ["--launch", dir.path, "\(cls)", "\(n)", round == rounds ? "last" : "more", "\(round)"]
            try! p.run(); p.waitUntilExit()
        }
    }
} }
pool.waitUntilAllOperationsAreFinished()

var passed = 0, worst = 0.0, held = 0
for cls in 0..<6 {
    var ok = 0, why: [String: Int] = [:]
    for n in 0..<sizes[cls] {
        let dir = root.appendingPathComponent("\(cls)-\(n)"), log = (try? String(contentsOf: dir.appendingPathComponent("ledger"), encoding: .utf8)) ?? ""
        let lines = log.components(separatedBy: "\n"), size = 1...Int.max
        let got = Dictionary(grouping: lines.filter { $0.hasPrefix("GOT ") }, by: { $0 }).mapValues(\.count)
        let seen = log.components(separatedBy: "SEEN ").dropFirst().map { s -> (bytes: Int, targets: String, text: String) in
            let w = s.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            return (Int(w[1]) ?? -1, w[2], String(s.components(separatedBy: " | ").dropFirst().joined(separator: " | ").prefix { _ in true }))
        }
        var fault: String?
        if seen.count < 2 { fault = "no second launch" }
        else if got.values.contains(where: { $0 > 1 }) { fault = "sent twice" }
        else {
            let first = seen[0], text = first.text.hasSuffix("\n") ? String(first.text.dropLast()) : first.text
            switch cls {
            case 0:
                let typed = lines.filter { $0.hasPrefix("TYPED ") }.map { $0.split(separator: " ") }.map { (Double($0[1])!, Int($0[2])!) }
                let died = Double(lines.first { $0.hasPrefix("DIED ") }!.split(separator: " ")[1])!
                let count = first.text.components(separatedBy: "\nGOT ")[0].components(separatedBy: "\nUPLOAD")[0].count - 1
                let lost = died - (typed.first { $0.1 > count }?.0 ?? died)
                worst = max(worst, lost)
                if lost > 1.2 { fault = "lost \(lost) s of typing" }
            case 1, 2: if !text.isEmpty || first.bytes >= 0 { fault = "finished draft came back" }
            case 3:
                if text.components(separatedBy: "\n")[0] != "post \(n)" || !size.contains(first.bytes) { fault = "draft gone" }
                else if first.targets != "instagram,threads" { fault = "retry would go to [\(first.targets)]" }
                else if got.count != 3 { fault = "a service never got it" }
            case 4: if !size.contains(first.bytes) || (n % 2 == 1 && !text.hasPrefix("post \(n)")) { fault = "draft gone" }
            default:
                held += 3 - got.count
                let left = seen.last!
                if got.count < 3, !left.text.hasPrefix("post \(n)") { fault = "gone though a service lacks it" }
                if got.count < 3, !left.targets.isEmpty { fault = "a service left unsent and still selected" }
            }
        }
        if let fault { why[fault, default: 0] += 1 } else { ok += 1 }
    }
    passed += ok
    print("  \(classes[cls]): \(ok)/\(sizes[cls]) \(why.isEmpty ? "" : "\(why)")")
}
print("  longest stretch of typing lost: \(Int(worst * 1000)) ms; sends left as \"may be out\" that never arrived: \(held)")
print("draft_kill_probe: \(passed)/\(total)")
exit(passed == total ? 0 : 1)
