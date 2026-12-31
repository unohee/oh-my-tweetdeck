// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhMyTweetDeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OhMyTweetDeck", targets: ["OhMyTweetDeck"]),
        .library(name: "OhMyTweetDeckCore", targets: ["OhMyTweetDeckCore"]),
    ],
    targets: [
        // UI-free logic: services, columns, text limits, publishers. Fully unit-tested.
        .target(name: "OhMyTweetDeckCore"),
        // SwiftUI + WKWebView app shell. Wrapped into a .app by scripts/build-app.sh.
        .executableTarget(
            name: "OhMyTweetDeck",
            dependencies: ["OhMyTweetDeckCore", "Sparkle"],
            // The .app bundles Sparkle.framework in Contents/Frameworks (scripts/build-app.sh).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Test host for scripts/test-update.sh: Sparkle's own update path, no GUI. Not shipped.
        .executableTarget(name: "UpdateProbe", dependencies: ["Sparkle"]),
        // Auto-update. Pinned and checksum-verified by scripts/fetch-sparkle.sh (run it once before
        // `swift build`; build-app.sh does). Not a remote binary target: SwiftPM's artifact
        // downloader hung on the dev Mac while curl fetched the same zip in seconds.
        .binaryTarget(name: "Sparkle", path: "Vendor/Sparkle/Sparkle.xcframework"),
        .testTarget(
            name: "OhMyTweetDeckCoreTests",
            dependencies: ["OhMyTweetDeckCore"],
            resources: [.copy("x-lengths.json")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
