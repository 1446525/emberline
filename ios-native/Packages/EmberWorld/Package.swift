// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EmberWorld",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EmberWorld", targets: ["EmberWorld"]),
    ],
    dependencies: [
        .package(path: "../EmberCore"),
    ],
    targets: [
        .target(
            name: "EmberWorld", dependencies: ["EmberCore"], path: "Sources/EmberWorld",
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
        .testTarget(name: "EmberWorldTests", dependencies: ["EmberWorld"], path: "Tests/EmberWorldTests"),
    ]
)
