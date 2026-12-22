// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Iris",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Iris"),
        .testTarget(name: "IrisTests", dependencies: ["Iris"])
    ]
)
