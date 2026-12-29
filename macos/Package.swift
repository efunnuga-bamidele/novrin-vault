// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-vault",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        .executableTarget(name: "NovrinVault", dependencies: [
            .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
