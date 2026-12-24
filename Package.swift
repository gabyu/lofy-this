// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "lofy-this",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LofyEngine", targets: ["LofyEngine"]),
        .executable(name: "lofy", targets: ["lofy"]),
        .executable(name: "LofyApp", targets: ["LofyApp"]),
    ],
    dependencies: [
        // Updates of the downloadable app. The only third-party dependency; the engine and CLI do not use it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "LofyEngine", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "lofy", dependencies: ["LofyEngine"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "LofyApp", dependencies: ["LofyEngine", .product(name: "Sparkle", package: "Sparkle")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LofyEngineTests", dependencies: ["LofyEngine"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
