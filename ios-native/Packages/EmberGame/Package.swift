// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EmberGame",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EmberGame", targets: ["EmberGame"]),
    ],
    dependencies: [
        .package(path: "../EmberCore"),
        .package(path: "../EmberWorld"),
    ],
    targets: [
        .target(
            name: "EmberGame", dependencies: ["EmberCore", "EmberWorld"], path: "Sources/EmberGame",
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
        .testTarget(name: "EmberGameTests", dependencies: ["EmberGame"], path: "Tests/EmberGameTests"),
    ]
)
