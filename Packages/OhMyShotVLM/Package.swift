// swift-tools-version: 6.2
import PackageDescription

/// The pieces of Xcode's "approachable concurrency" plus explicit member imports, as in OhMyShotKit.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

// The document model of the VLM pack (PaddleOCR-VL on MLX, Docs/ocr.md › The VLM pack), apart from OhMyShotKit so
// that only the text reader links MLX and the kit's own builds and tests never compile it. MLX's Metal kernels are
// compiled only by xcodebuild (SwiftPM can't), so `swift build` here checks the code but can't run it on the GPU.
let package = Package(
    name: "OhMyShotVLM",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OMSVLM", targets: ["OMSVLM"]),
    ],
    dependencies: [
        .package(path: "../OhMyShotSupport"),
        // Scripts/test.sh can exercise the same package and Metal archive as the app.
        // Standalone tools resolve the original MLX 0.32.3 used by the port.
        Context.environment["OMS_TEST_USE_APP_MLX"] == "1"
            ? .package(path: "../Generated/mlx-swift")
            : .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.32.3"),
    ],
    targets: [
        .target(
            name: "OMSVLM",
            dependencies: [
                .product(name: "OMSPixels", package: "OhMyShotSupport"),
                .product(name: "MLX", package: "mlx-swift"),
            ],
            exclude: ["Package.swift"],
            swiftSettings: swiftSettings
        ),
        // Compares the Swift reading, stage by stage, with Tools/l3-spike/vlm_stages.py's.
        .executableTarget(
            name: "vlm-check",
            dependencies: ["OMSVLM", .product(name: "MLX", package: "mlx-swift")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSVLMTests",
            dependencies: ["OMSVLM", .product(name: "MLX", package: "mlx-swift")],
            swiftSettings: swiftSettings
        ),
    ]
)
