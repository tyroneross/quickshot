// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuickShot",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "QuickShot", targets: ["QuickShot"]),
               .executable(name: "quickshot-cli", targets: ["QuickShotCLI"])],
    targets: [
        .target(name: "QuickShotCore"),
        .target(name: "ClipboardCore"),
        .executableTarget(name: "QuickShotCLI", dependencies: ["QuickShotCore", "ClipboardCore"]),
        .testTarget(name: "QuickShotCLITests", dependencies: ["QuickShotCLI", "QuickShotCore", "ClipboardCore", "TestSupport"]),
        .executableTarget(name: "QuickShot", dependencies: ["QuickShotCore", "ClipboardCore"]),
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "QuickShotCoreTests", dependencies: ["QuickShotCore", "TestSupport"]),
        .testTarget(name: "ClipboardCoreTests", dependencies: ["ClipboardCore", "TestSupport"]),
        .testTarget(name: "QuickShotTests", dependencies: ["QuickShot", "QuickShotCore", "ClipboardCore", "TestSupport"]),
    ]
)
