// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GlideMouse",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GlideMouse", targets: ["GlideMouse"])],
    targets: [
        .target(name: "MouseCore"),
        .executableTarget(name: "GlideMouse", dependencies: ["MouseCore"]),
        .testTarget(name: "MouseCoreTests", dependencies: ["MouseCore"])
    ],
    swiftLanguageModes: [.v5]
)
