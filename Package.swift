// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Iris",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")],
    targets: [
        .executableTarget(name: "Iris", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "IrisTests", dependencies: ["Iris"])
    ]
)
