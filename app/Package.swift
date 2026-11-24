// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Glowworm",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Glowworm"),
        .testTarget(name: "GlowwormTests", dependencies: ["Glowworm"]),
    ],
    swiftLanguageModes: [.v5]
)
