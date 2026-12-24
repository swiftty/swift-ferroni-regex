// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "swift-ferroni-regex",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(
            name: "FerroniRegex",
            targets: ["FerroniRegex"],
        )
    ],
    dependencies: [
        // AUTO GENERATED ↓: swift-project-starter: deps
        .package(url: "https://github.com/swiftty/swift-format-plugin.git", from: "1.0.0")
        // AUTO GENERATED ↑: swift-project-starter: deps
    ],
    targets: [
        // Built from rust/ferroni-ffi by scripts/build-artifactbundle.sh.
        .binaryTarget(
            name: "CFerroni",
            url: "https://github.com/swiftty/swift-ferroni-regex/releases/download/0.20902.4/CFerroni-universal.artifactbundle.zip",
            checksum: "5635a971a0587fc1c37031194165b73c29d31777a1d2aa1aaa40a311f0645768"
        ),
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "FerroniRegex",
            dependencies: ["CFerroni"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
                .enableExperimentalFeature("Lifetimes"),
            ],
        ),
        .testTarget(
            name: "FerroniRegexTests",
            dependencies: ["FerroniRegex"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency")
            ],
        ),
    ],
)

// AUTO GENERATED ↓: swift-project-starter: settings
for target in package.targets {
    if [.executable, .test, .regular].contains(target.type) {
        target.swiftSettings =
            (target.swiftSettings ?? []) + [
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("MemberImportVisibility"),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("ImmutableWeakCaptures"),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        target.plugins =
            (target.plugins ?? []) + [
                .plugin(name: "Lint", package: "swift-format-plugin")
            ]
    }
}
// AUTO GENERATED ↑: swift-project-starter: settings
