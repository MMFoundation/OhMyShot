// swift-tools-version: 6.2
import PackageDescription

/// The pieces of Xcode's "approachable concurrency" plus explicit member imports, for every target.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

// Separate products keep exactly one copy of each leaf library in the app.
// Neither library provides Shortcuts actions.
let package = Package(
    name: "OhMyShotSupport",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OMSPixels", type: .dynamic, targets: ["OMSPixels"]),
        .library(name: "OMSProcessSupport", type: .dynamic, targets: ["OMSProcessSupport"]),
    ],
    targets: [
        .target(name: "OMSPixels", swiftSettings: swiftSettings + [.unsafeFlags(["-O"])]),
        .target(name: "OMSProcessSupport", swiftSettings: swiftSettings),
    ]
)
