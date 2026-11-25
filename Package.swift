// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PolaClip",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PolaClip", path: "Sources/PolaClip"),
        .testTarget(name: "PolaClipTests", dependencies: ["PolaClip"], path: "Tests/PolaClipTests")
    ]
)
