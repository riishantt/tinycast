// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "TinycastWorkspace",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FileIndexing", targets: ["FileIndexing"]),
        .library(name: "ProcessIO", targets: ["ProcessIO"])
    ],
    dependencies: [
        .package(path: "Packages/CalculatorEngine"),
        .package(path: "Packages/SyntaxHighlighting")
    ],
    targets: [
        .target(name: "FileIndexing"),
        .target(name: "ProcessIO"),
        .target(
            name: "Tinycast",
            dependencies: [
                "CalculatorEngine", "SyntaxHighlighting", "FileIndexing", "ProcessIO"
            ],
            path: "Tinycast",
            exclude: [
                "Assets.xcassets", "tinycast.icon", "Info.plist", "Tinycast.entitlements",
                "TinycastCloud.entitlements"
            ],
            resources: [
                .process("Resources/Localizable.xcstrings"), .process("Resources/InfoPlist.xcstrings"),
                .copy("Resources/EmojiKeywords"),
                .copy("Resources/NowPlaying.js")
            ]),
        .executableTarget(name: "ClipboardTextHelper", path: "Helpers/ClipboardTextHelper"),
        .executableTarget(
            name: "FileIndexHelper", dependencies: ["FileIndexing"], path: "Helpers/FileIndexHelper"),
        .testTarget(
            name: "TinycastTests",
            dependencies: [
                "Tinycast", "CalculatorEngine", "FileIndexing", "ProcessIO",
                "ClipboardTextHelper"
            ],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "TinycastEndToEndTests", exclude: ["TinycastEndToEndTests.entitlements"]),
        .testTarget(
            name: "CalculatorEngineTests", dependencies: ["CalculatorEngine"],
            path: "Packages/CalculatorEngine/Tests/CalculatorEngineTests"),
        .testTarget(
            name: "SyntaxHighlightingTests", dependencies: ["SyntaxHighlighting"],
            path: "Packages/SyntaxHighlighting/Tests/SyntaxHighlightingTests")
    ]
)
