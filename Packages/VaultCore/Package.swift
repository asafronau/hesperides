// swift-tools-version: 6.2
import PackageDescription

/// AppCore is main-actor code by default, with the same concurrency settings as the app
/// targets that use it (Xcode's "Approachable Concurrency").
let appSettings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "VaultCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "VaultCore", targets: ["VaultCore"]),
        .library(name: "AppCore", targets: ["AppCore"]),
    ],
    targets: [
        .target(
            name: "CArgon2",
            exclude: ["LICENSE", "README.md"],
            cSettings: [
                .headerSearchPath("."),
                .unsafeFlags(["-O3"]),
            ]
        ),
        /// Vault format, crypto, model, storage and sync transport. No UI, no app state.
        .target(
            name: "VaultCore",
            dependencies: ["CArgon2"]
        ),
        /// App state shared by the macOS and iOS apps (unlock/lock, auto-lock, editing,
        /// clipboard, sync coordination). No SwiftUI: the views live in the app targets.
        .target(
            name: "AppCore",
            dependencies: ["VaultCore"],
            swiftSettings: appSettings
        ),
        .testTarget(
            name: "VaultCoreTests",
            dependencies: ["VaultCore", "CArgon2"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "VaultCore"],
            swiftSettings: appSettings
        ),
    ]
)
