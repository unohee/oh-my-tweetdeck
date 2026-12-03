// UpdateProbe: drives Sparkle's own update path for scripts/test-update.sh, without a GUI.
//
// It is a minimal sparkle-cli (Sparkle's command-line driver, which the Sparkle release
// artifacts do not ship): an SPUUpdater whose host and application bundle is the given .app,
// with a user driver that accepts every step. Sparkle itself downloads the update, checks the
// EdDSA signature and code-signing continuity, and installs it with its own installer.
// The updated app is never launched (relaunch is refused).
//
// Usage: UpdateProbe <path/to/App.app> <feed-url>
// Exit:  0 = an update was installed, 3 = no update found, 1 = any other failure.
import Foundation
import Sparkle

func log(_ message: String) {
    FileHandle.standardError.write(Data("UpdateProbe: \(message)\n".utf8))
}

var installed = false

final class AcceptingUserDriver: NSObject, SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { log("checking for updates") }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        log("update found: \(appcastItem.displayVersionString) (build \(appcastItem.versionString))")
        reply(appcastItem.isInformationOnlyUpdate ? .dismiss : .install)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        log("no update: \(error.localizedDescription)")
        acknowledgement()
    }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        log("updater error: \(error.localizedDescription)")
        acknowledgement()
    }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { log("downloading") }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() { log("extracting") }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        log("installing")
        reply(.install)
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {}
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        log("installed (relaunched: \(relaunched))")
        installed = true
        acknowledgement()
    }
    func showUpdateInFocus() {}
    func dismissUpdateInstallation() {}
}

final class ProbeDelegate: NSObject, SPUUpdaterDelegate {
    let feed: String
    init(feed: String) { self.feed = feed }
    func feedURLString(for updater: SPUUpdater) -> String? { feed }
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { false }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error = error as NSError? {
            if error.domain == SUSparkleErrorDomain, error.code == Int(SUError.noUpdateError.rawValue) {
                log("finished: no update")
                exit(3)
            }
            log("finished with error \(error.domain) \(error.code): \(error.localizedDescription)")
            exit(1)
        }
        log(installed ? "finished: update installed" : "finished without installing")
        exit(installed ? 0 : 1)
    }
}

let args = CommandLine.arguments
guard args.count == 3, let bundle = Bundle(path: args[1]) else {
    log("usage: UpdateProbe <path/to/App.app> <feed-url>")
    exit(2)
}
let delegate = ProbeDelegate(feed: args[2])
let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
                         userDriver: AcceptingUserDriver(), delegate: delegate)
do {
    try updater.start()
} catch {
    log("cannot start updater: \(error.localizedDescription)")
    exit(1)
}
updater.checkForUpdates()
// Safety net: Sparkle reports the end of the cycle through the delegate, which exits.
DispatchQueue.main.asyncAfter(deadline: .now() + 240) {
    log("timed out")
    exit(1)
}
RunLoop.main.run()
