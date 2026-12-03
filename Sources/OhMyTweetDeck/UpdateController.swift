import Combine
import Foundation
import Sparkle

/// Sparkle auto-update. The feed (SUFeedURL) and the EdDSA public key (SUPublicEDKey) are in
/// Info.plist; scripts/release.sh publishes a signed appcast.xml with every GitHub Release.
///
/// The updater only starts inside the .app bundle: `swift run` has no Info.plist feed, and a
/// bare executable cannot be replaced in place. Sparkle's own update dialog offers the
/// "download and install automatically" choice, so there is no separate setting here.
@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    private let controller: SPUStandardUpdaterController?

    init() {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
        else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}
