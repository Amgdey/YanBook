// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BookSourceEngine",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "BookSourceEngine",
            targets: ["BookSourceEngine"]
        )
    ],
    targets: [
        .target(
            name: "BookSourceEngine",
            dependencies: [],
            path: "Sources/BookSourceEngine"
        ),
        .testTarget(
            name: "BookSourceEngineTests",
            dependencies: ["BookSourceEngine"],
            path: "Tests/BookSourceEngineTests"
        )
    ]
)
