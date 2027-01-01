// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "RouteHubCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RouteHubCore", targets: ["RouteHubCore"]),
        // Paths, socket and byte relay only. The connector links this target alone, so the
        // process every agent spawns does not carry the MCP SDK.
        .library(name: "RouteHubIPC", targets: ["RouteHubIPC"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.7.8"),
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1")
    ],
    targets: [
        .target(name: "RouteHubIPC"),
        .target(
            name: "RouteHubCore",
            dependencies: [
                "RouteHubIPC", .product(name: "MCP", package: "swift-sdk"), "Yams",
                .product(name: "HeapModule", package: "swift-collections"),
                .product(name: "DequeModule", package: "swift-collections"),
            ],
            resources: [.process("Resources")]
        ),
        // A small stdio MCP used by the tests. Not a product: it never ships.
        .executableTarget(
            name: "routehub-fixture",
            dependencies: [.product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "RouteHubCoreTests",
            dependencies: ["RouteHubCore", "RouteHubIPC", "routehub-fixture"]
        ),
    ]
)
