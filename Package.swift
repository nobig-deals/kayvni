// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "kayvni",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "NodCore", targets: ["NodCore"]),
        .library(name: "NodAI", targets: ["NodAI"]),
        .library(name: "NodSync", targets: ["NodSync"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "NodCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "NodAI", dependencies: ["NodCore"]),
        .target(name: "NodSync", dependencies: ["NodCore"]),
        .executableTarget(name: "nod-bench", dependencies: ["NodCore"], path: "Sources/NodBench"),
        .testTarget(name: "NodCoreTests", dependencies: ["NodCore"]),
        .testTarget(name: "NodAITests", dependencies: ["NodAI", "NodCore"]),
        .testTarget(name: "NodSyncTests", dependencies: ["NodSync", "NodCore"]),
    ]
)
