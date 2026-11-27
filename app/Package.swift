// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Bookworm",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Bookworm"),
        .testTarget(name: "BookwormTests", dependencies: ["Bookworm"]),
    ],
    swiftLanguageModes: [.v5]
)
