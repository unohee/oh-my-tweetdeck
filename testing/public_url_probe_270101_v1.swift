// Created: 2027-01-01
// Purpose: a post whose picture Threads or Instagram cannot use says which address to open, and that Accounts' Public URL
//          made it when a file was attached; other refusals do not, and the app sends nothing but to storage and service
// Dependencies: testing/run_model_probe.sh; fake storage and Graph API (URLProtocol), no network, nothing posted
// Test Status: prints k/N
import AppKit
import OhMyTweetDeckCore

enum Answer { case posted, containerError, unfetchable, badToken }

final class Net: URLProtocol {
    nonisolated(unsafe) static var answer = Answer.posted, strays = 0, unsigned = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, isSigned = request.value(forHTTPHeaderField: "Authorization") != nil
        var status = 200, body = ""
        if !isSigned { Self.unsigned += 1 }
        if url.host?.hasPrefix("graph.") == true {
            switch Self.answer {
            case .posted: body = #"{"id":"c","status":"FINISHED","status_code":"FINISHED"}"#
            case .containerError: body = #"{"id":"c","status":"ERROR","status_code":"ERROR"}"#
            case .unfetchable: status = 400; body = #"{"error":{"message":"The media could not be fetched from this uri","code":9004}}"#
            case .badToken: status = 400; body = #"{"error":{"message":"Invalid OAuth access token","code":190}}"#
            }
        } else if url.host != "s3.us-west-2.amazonaws.com" { Self.strays += 1 }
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
        for (answer, hasFile) in [(Answer.posted, true), (.posted, false), (.containerError, true), (.containerError, false), (.unfetchable, true), (.unfetchable, false), (.badToken, true), (.badToken, false)]
        where !(service == .threads && answer == .unfetchable) {
            (Net.answer, Net.strays, Net.unsigned) = (answer, 0, 0)
            let m = AppModel(store: ColumnStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("omt-\(UUID().uuidString)/columns.json")), credentials: InMemoryCredentialStore([
                .threadsUserID: "1", .threadsAccessToken: "t", .instagramUserID: "2", .instagramAccessToken: "t", .storageEndpoint: "https://s3.us-west-2.amazonaws.com/pics",
                .storageBucket: "pics", .storageAccessKeyID: "AK", .storageSecretAccessKey: "SK", .storagePublicBaseURL: "pub-1.r2.dev"]))
            for s in Service.postTargets where m.targets.contains(s) != (s == service) { m.toggleTarget(s) }
            m.draftText = "hi"
            if hasFile { m.draftAttachment = file } else { m.draftImageURL = "https://img.example/a.jpg" }
            m.post()
            while m.isPosting { try? await Task.sleep(for: .milliseconds(5)) }
            let outcome = "\(m.outcomes[service].map { "\($0)" } ?? "none")"
            let address = hasFile ? "Check that anyone can open https://pub-1.r2.dev/omt/" : "Check that anyone can open https://img.example/a.jpg"
            let isWorded = switch answer {
            case .posted: outcome.contains("posted")
            case .badToken: outcome.contains("Invalid OAuth") && !outcome.contains("Check that")
            case .containerError, .unfetchable: outcome.contains(address) && outcome.contains("Public URL in Accounts") == hasFile
            }
            let isRight = isWorded && Net.strays == 0 && Net.unsigned == 0
            n += 1; good += isRight ? 1 : 0
            if !isRight { print("\(service), \(answer), file \(hasFile): \(outcome), \(Net.unsigned) unsigned, \(Net.strays) strays") }
        }
    }
    print("public_url_probe: \(good)/\(n)")
    exit(good == n ? 0 : 1)
}
NSApplication.shared.run()
