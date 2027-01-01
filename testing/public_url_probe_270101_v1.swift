// Created: 2027-01-01
// Purpose: a post with a file that Threads or Instagram refuses names the Public URL when that does not show the picture,
//          and keeps the service's own reason in every other case
// Dependencies: testing/run_model_probe.sh; fake storage and Graph API (URLProtocol), no network, nothing posted
// Test Status: prints k/N
import AppKit
import OhMyTweetDeckCore

final class Net: URLProtocol {
    nonisolated(unsafe) static var picture = 200, isRefused = false, wasRead = false, unsigned = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, isSigned = request.value(forHTTPHeaderField: "Authorization") != nil
        var status = 200, body = ""
        if url.host == "pub-1.r2.dev" {
            Self.wasRead = true; status = Self.picture
        } else {
            if !isSigned { Self.unsigned += 1 }
            if url.host?.hasPrefix("graph.") == true {
                body = Self.isRefused ? #"{"id":"c","status":"ERROR","status_code":"ERROR","error_message":"SERVICE SAYS NO"}"# : #"{"id":"c","status":"FINISHED","status_code":"FINISHED"}"#
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
}

URLProtocol.registerClass(Net.self)
NSApplication.shared.setActivationPolicy(.prohibited)
let file = FileManager.default.temporaryDirectory.appendingPathComponent("omt-\(UUID().uuidString).png")
let dot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
try! dot.representation(using: .png, properties: [:])!.write(to: file)

Task { @MainActor in
    var good = 0, n = 0
    for service in [Service.threads, .instagram] {
        for (isRefused, picture, hasFile) in [(true, 404, true), (true, 403, true), (true, 401, true), (true, 200, true), (true, 503, true), (false, 404, true), (false, 200, true), (true, 404, false)] {
            (Net.isRefused, Net.picture, Net.wasRead, Net.unsigned) = (isRefused, picture, false, 0)
            let m = AppModel(store: ColumnStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("omt-\(UUID().uuidString)/columns.json")), credentials: InMemoryCredentialStore([
                .threadsUserID: "1", .threadsAccessToken: "t", .instagramUserID: "2", .instagramAccessToken: "t", .storageEndpoint: "https://s3.us-west-2.amazonaws.com/pics",
                .storageBucket: "pics", .storageAccessKeyID: "AK", .storageSecretAccessKey: "SK", .storagePublicBaseURL: "pub-1.r2.dev"]))
            for s in Service.postTargets where m.targets.contains(s) != (s == service) { m.toggleTarget(s) }
            m.draftText = "hi"
            if hasFile { m.draftAttachment = file } else { m.draftImageURL = "https://img.example/a.jpg" }
            m.post()
            while m.isPosting { try? await Task.sleep(for: .milliseconds(5)) }
            let outcome = "\(m.outcomes[service].map { "\($0)" } ?? "none")", isNamed = outcome.contains("Public URL does not show it (HTTP \(picture))")
            let shouldName = isRefused && hasFile && [401, 403, 404].contains(picture)
            let isRight = Net.unsigned == 0 && isNamed == shouldName && (isRefused ? shouldName || outcome.contains(service == .threads ? "SERVICE SAYS NO" : "ERROR") : outcome.contains("posted") && !Net.wasRead)
            n += 1; good += isRight ? 1 : 0
            if !isRight { print("\(service), refused \(isRefused), picture \(picture), file \(hasFile): \(outcome), \(Net.unsigned) unsigned") }
        }
    }
    print("public_url_probe: \(good)/\(n)")
    exit(good == n ? 0 : 1)
}
NSApplication.shared.run()
