// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lazo",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "LazoCore", targets: ["LazoCore"]),
        .executable(name: "lazo", targets: ["LazoCLI"]),
        .executable(name: "LazoApp", targets: ["LazoApp"]),
    ],
    targets: [
        .target(
            name: "LazoCore",
            path: "Sources/LazoCore"
        ),
        .executableTarget(
            name: "LazoCLI",
            dependencies: ["LazoCore"],
            path: "Sources/LazoCLI"
        ),
        .executableTarget(
            name: "LazoApp",
            dependencies: ["LazoCore"],
            path: "Sources/LazoApp"
        ),
        .testTarget(
            name: "LazoCoreTests",
            dependencies: ["LazoCore"],
            path: "Tests/LazoCoreTests"
        ),
    ]
)
