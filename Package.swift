// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "GlobalMemoryAssistant",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "GlobalMemoryAssistant", targets: ["GlobalMemoryAssistant"]),
    ],
    targets: [
        .executableTarget(
            name: "GlobalMemoryAssistant",
            path: "Sources/GlobalMemoryAssistant"
        ),
    ]
)
