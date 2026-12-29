// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-vault",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        // Fast also in a debug build: the tests change every single byte of a vault
        .target(name: "VaultCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        // Only for the tests: saves without end until it is killed. It is not in the app
        .executableTarget(name: "VaultHammer", dependencies: ["VaultCore"]),
        .executableTarget(name: "NovrinVault", dependencies: [
            "VaultCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
        .testTarget(name: "VaultCoreTests", dependencies: ["VaultCore", "VaultHammer"]),
        .testTarget(name: "NovrinVaultTests", dependencies: ["NovrinVault", "VaultCore"]),
    ],
    swiftLanguageModes: [.v6]
)
