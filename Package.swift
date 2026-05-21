// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CopyNest",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "CopyNestCore", targets: ["CopyNestCore"]),
        .library(name: "CopyNestUI", targets: ["CopyNestUI"]),
        .executable(name: "CopyNestApp", targets: ["CopyNestApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", from: "2.0.0")
    ],
    targets: [
        .target(
            name: "CopyNestCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/CopyNestCore"
        ),
        .target(
            name: "CopyNestUI",
            dependencies: [
                "CopyNestCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
            ],
            path: "Sources/CopyNestUI"
        ),
        .executableTarget(
            name: "CopyNestApp",
            dependencies: ["CopyNestCore", "CopyNestUI"],
            path: "Sources/CopyNestApp",
            exclude: ["Resources/Info.plist", "Resources/CopyNest.entitlements"],
            resources: [
                .process("Resources/Assets.xcassets")
            ]
        ),
        .testTarget(
            name: "CopyNestCoreTests",
            dependencies: ["CopyNestCore"],
            path: "Tests/CopyNestCoreTests"
        ),
        .testTarget(
            name: "CopyNestUITests",
            dependencies: ["CopyNestUI"],
            path: "Tests/CopyNestUITests"
        )
    ]
)
