// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KvotarCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KvotarCore", targets: ["KvotarCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // Compressed Codex session logs (`.jsonl.zst`) are read with the official zstd library,
        // pinned to one release and used for decompression only (`ZstdStreamReader`). 1.6.0
        // fixes a fault in streaming decompression of malformed input, the one call made here.
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.6.0")
    ],
    targets: [
        .target(
            name: "KvotarCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "libzstd", package: "zstd")
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "KvotarCoreTests",
            dependencies: [
                "KvotarCore",
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        )
    ]
)
