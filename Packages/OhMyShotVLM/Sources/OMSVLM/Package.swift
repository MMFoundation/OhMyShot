// swift-tools-version: 6.2
import PackageDescription

/// The pieces of Xcode's "approachable concurrency" plus explicit member imports, as in OhMyShotKit.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

// Xcode builds the same model with the source package prepared by Scripts/bootstrap.sh.
// The outer package keeps its upstream dependency for standalone SwiftPM tests.
let package = Package(
    name: "OhMyShotVLM",
    platforms: [.macOS(.v15)],
    products: [.library(name: "OMSVLM", targets: ["OMSVLM"])],
    dependencies: [
        .package(path: "../../../OhMyShotSupport"),
        .package(path: "../../../Generated/mlx-swift"),
    ],
    targets: [
        .target(
            name: "OMSVLM",
            dependencies: [
                .product(name: "OMSPixels", package: "OhMyShotSupport"),
                .product(name: "MLX", package: "mlx-swift"),
            ],
            path: ".",
            swiftSettings: swiftSettings
        ),
    ]
)
