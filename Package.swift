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
        // Re-exports the JavaScriptCore execution-time-limit watchdog symbol that the
        // public SDK headers omit (see Sources/CJSCPrivate/include/CJSCPrivate.h), so
        // TransformEngine can arm a real abort on a runaway user script.
        .target(
            name: "CJSCPrivate",
            path: "Sources/CJSCPrivate",
            linkerSettings: [
                .linkedFramework("JavaScriptCore")
            ]
        ),
        .target(
            name: "CopyNestCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                "CJSCPrivate"
            ],
            path: "Sources/CopyNestCore",
            resources: [
                // The bundled update notes (ui-10), read via Bundle.module in ReleaseNotesLoader.
                // `.process` copies it flat into the target's resource bundle, which is exactly
                // what bundle.url(forResource:withExtension:) expects. The signable .app gets it
                // for free because project.yml pulls CopyNestCore as a package product, so this
                // resource bundle travels in -- do NOT also list it in project.yml's app sources.
                .process("Resources/release-notes.json"),
                // The About window's Acknowledgements reader (ui-11). The app's own GPL v3 plus the
                // bundled dependency licenses (GRDB MIT, KeyboardShortcuts MIT), read via
                // Bundle.module in LicenseTextLoader. Bundling the dependency licenses + showing the
                // app's GPL is the GPL-compliance point. `.process` copies each flat into the resource
                // bundle, which is what bundle.url(forResource:withExtension:"txt") expects. They ride
                // into the signed .app via the CopyNestCore package product (no project.yml change).
                .process("Resources/copynest-gpl.txt"),
                .process("Resources/grdb-license.txt"),
                .process("Resources/keyboardshortcuts-license.txt")
            ]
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
