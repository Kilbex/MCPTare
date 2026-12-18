// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MCPTare",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MCPTareKit", targets: ["MCPTareKit"]),
        .executable(name: "mcptare", targets: ["MCPTareCLI"]),
    ],
    targets: [
        .target(
            name: "MCPTareKit",
            path: "Sources/MCPTareKit"
        ),
        .executableTarget(
            name: "MCPTareCLI",
            dependencies: ["MCPTareKit"],
            path: "Sources/MCPTareCLI"
        ),
        .testTarget(
            name: "MCPTareTests",
            dependencies: ["MCPTareKit"],
            path: "Tests/MCPTareTests"
        ),
    ]
)
