// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "lapin",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "lapin", targets: ["lapin"]),
        .library(name: "LapinCore", targets: ["LapinCore"]),
    ],
    targets: [
        // Security comes in through `import Security`.
        .target(name: "LapinCore"),
        .executableTarget(name: "lapin", dependencies: ["LapinCore"]),
        .testTarget(name: "LapinCoreTests", dependencies: ["LapinCore"]),
    ]
)
