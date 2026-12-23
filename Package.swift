// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacImageViewer",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ViewerCore"),
        .executableTarget(name: "MacImageViewer", dependencies: ["ViewerCore"]),
        .executableTarget(name: "CoreChecks", dependencies: ["ViewerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
