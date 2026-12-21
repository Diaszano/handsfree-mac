// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "handsfree-mac",
    platforms: [
        .macOS("15.0")
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "handsfree-mac",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk")
            ],
            path: "Sources/MCPServer"
        ),
        .executableTarget(
            name: "screenshot-helper",
            path: "Sources/ScreenshotHelper"
        ),
        .testTarget(
            name: "MCPServerTests",
            dependencies: [
                "handsfree-mac"
            ],
            path: "Tests/MCPServerTests"
        ),
    ]
)
