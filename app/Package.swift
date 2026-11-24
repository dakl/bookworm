// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Reader",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Reader"),
        .testTarget(name: "ReaderTests", dependencies: ["Reader"]),
    ],
    swiftLanguageModes: [.v5]
)
