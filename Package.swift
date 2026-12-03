// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "lapin",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "lapin", targets: ["lapin"]),
    ],
    targets: [
        // Same sources as the Xcode project; Security comes in through `import Security`.
        .executableTarget(name: "lapin", path: "lapin"),
        .testTarget(name: "lapinTests", dependencies: ["lapin"], path: "Tests/lapinTests"),
    ]
)
