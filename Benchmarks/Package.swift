// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Benchmarks",
    platforms: [
        .macOS(.v26)
    ],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/ordo-one/benchmark.git", from: "1.44.1"),
    ],
    targets: [
        .executableTarget(
            name: "FerroniRegexBenchmarks",
            dependencies: [
                .product(name: "FerroniRegex", package: "swift-ferroni-regex"),
                .product(name: "Benchmark", package: "benchmark"),
            ],
            path: "Benchmarks/FerroniRegex",
            plugins: [
                .plugin(name: "BenchmarkPlugin", package: "benchmark")
            ],
        )
    ],
)
