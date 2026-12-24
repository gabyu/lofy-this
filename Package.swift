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
    targets: [
        .target(name: "LofyEngine", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "lofy", dependencies: ["LofyEngine"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "LofyApp", dependencies: ["LofyEngine"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LofyEngineTests", dependencies: ["LofyEngine"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
