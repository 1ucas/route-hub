// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MCPHubCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MCPHubCore", targets: ["MCPHubCore"]),
        // Paths, socket and byte relay only. The connector links this target alone, so the
        // process every agent spawns does not carry the MCP SDK.
        .library(name: "MCPHubIPC", targets: ["MCPHubIPC"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0")
    ],
    targets: [
        .target(name: "MCPHubIPC"),
        .target(
            name: "MCPHubCore",
            dependencies: ["MCPHubIPC", .product(name: "MCP", package: "swift-sdk")]
        ),
        // A small stdio MCP used by the tests. Not a product: it never ships.
        .executableTarget(
            name: "mcphub-fixture",
            dependencies: [.product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "MCPHubCoreTests",
            dependencies: ["MCPHubCore", "MCPHubIPC", "mcphub-fixture"]
        ),
    ]
)
