// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VaultCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "VaultCore", targets: ["VaultCore"]),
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
        .target(
            name: "VaultCore",
            dependencies: ["CArgon2"]
        ),
        .testTarget(
            name: "VaultCoreTests",
            dependencies: ["VaultCore", "CArgon2"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
