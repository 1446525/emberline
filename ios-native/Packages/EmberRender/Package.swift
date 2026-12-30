// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EmberRender",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EmberRender", targets: ["EmberRender"]),
    ],
    dependencies: [
        .package(path: "../EmberCore"),
        .package(path: "../EmberWorld"),
        .package(path: "../EmberGame"),
    ],
    targets: [
        .target(
            name: "EmberRender",
            dependencies: ["EmberCore", "EmberWorld", "EmberGame"],
            path: "Sources/EmberRender",
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
    ]
)
