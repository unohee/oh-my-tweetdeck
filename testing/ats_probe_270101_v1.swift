// Created: 2027-01-01
// Purpose: whether Accounts refuses exactly the http:// AI servers that App Transport Security would refuse the app
// Dependencies: testing/run_ats_probe.sh (builds the bundle and serves HTTP on this Mac)
// Test Status: prints macOS's answer and Accounts' for every address, then k/N that agree
import Foundation
import OhMyTweetDeckCore

let session = URLSession(configuration: .ephemeral)
var agreed = 0
let addresses = CommandLine.arguments.dropFirst()
for address in addresses {
    var request = URLRequest(url: URL(string: address)!)
    request.timeoutInterval = 2
    var code = 0
    do { _ = try await session.data(for: request) } catch { code = (error as NSError).code }
    let isAllowed = code != NSURLErrorAppTransportSecurityRequiresSecureConnection
    let isReady = AccountSettings { [.aiProvider: "custom", .aiBaseURL: address, .aiModel: "m"][$0] }.ai.value != nil
    agreed += isAllowed == isReady ? 1 : 0
    print("\(isAllowed == isReady ? "same " : "WRONG")  macOS \(isAllowed ? "allows" : "blocks")  Accounts \(isReady ? "ready " : "refuses")  \(address)\(code == 0 ? "" : " (\(code))")")
}
print("ats_probe: \(agreed)/\(addresses.count)")
