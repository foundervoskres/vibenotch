// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "VibeNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VibeNotch", targets: ["VibeNotch"]),
        .executable(name: "vibenotch-hook", targets: ["vibenotch-hook"]),
    ],
    targets: [
        .target(name: "VibeNotchKit"),
        .executableTarget(name: "VibeNotch", dependencies: ["VibeNotchKit"]),
        .executableTarget(name: "vibenotch-hook", dependencies: ["VibeNotchKit"]),
        .testTarget(name: "VibeNotchKitTests", dependencies: ["VibeNotchKit"]),
        .testTarget(name: "VibeNotchTests", dependencies: ["VibeNotch", "VibeNotchKit"]),
    ],
    swiftLanguageModes: [.v5]
)
