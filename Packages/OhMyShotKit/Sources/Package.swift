// swift-tools-version: 6.2
import PackageDescription

/// The pieces of Xcode's "approachable concurrency" plus explicit member imports, for every target.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

// Shared code for the application, the headless Studio CLI and the OCR helper.
// The app and its clients consume concrete products across the package boundary.
let package = Package(
    name: "OhMyShotRuntime",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OMSRuntime", type: .dynamic, targets: ["OMSStudio", "OMSMedia"]),
        .library(name: "OMSRecognition", type: .dynamic, targets: ["OMSOCR"]),
        .library(name: "OMSOCR", targets: ["OMSOCR"]),
    ],
    dependencies: [
        .package(path: "../../OhMyShotSupport"),
    ],
    targets: [
        .target(
            name: "OMSOCR",
            dependencies: [.product(name: "OMSPixels", package: "OhMyShotSupport")],
            path: "OMSOCR",
            swiftSettings: swiftSettings
        ),
        .target(name: "OMSMedia", path: "OMSMedia", swiftSettings: swiftSettings),
        .target(
            name: "OMSStudio",
            dependencies: ["OMSMedia", .product(name: "OMSProcessSupport", package: "OhMyShotSupport")],
            path: "OMSStudio",
            resources: [.process("Resources")],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
    ]
)
