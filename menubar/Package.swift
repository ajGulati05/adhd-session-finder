// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SessionFinder",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "SessionFinder"),
        .testTarget(name: "SessionFinderTests", dependencies: ["SessionFinder"]),
    ],
    swiftLanguageModes: [.v5]
)
