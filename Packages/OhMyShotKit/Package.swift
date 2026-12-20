// swift-tools-version: 6.2
import PackageDescription

/// The pieces of Xcode's "approachable concurrency" plus explicit member imports, for every target.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let runtime = Target.Dependency.product(name: "OMSRuntime", package: "OhMyShotRuntime")
let recognition = Target.Dependency.product(name: "OMSRecognition", package: "OhMyShotRuntime")
let processSupport = Target.Dependency.product(name: "OMSProcessSupport", package: "OhMyShotSupport")
let pixels = Target.Dependency.product(name: "OMSPixels", package: "OhMyShotSupport")

let package = Package(
    name: "OhMyShotKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OMSCore", targets: ["OMSCore"]),
        .library(name: "OMSDesign", targets: ["OMSDesign"]),
        .library(name: "OMSStudioUI", targets: ["OMSStudioUI"]),
        .library(name: "OMSCapture", targets: ["OMSCapture"]),
        .library(name: "OMSUI", targets: ["OMSUI"]),
        .library(name: "OMSAnnotate", targets: ["OMSAnnotate"]),
        .library(name: "OMSRecording", targets: ["OMSRecording"]),
    ],
    dependencies: [
        .package(name: "OhMyShotRuntime", path: "Sources"),
        .package(path: "../OhMyShotSupport"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", .upToNextMinor(from: "3.1.0")),
    ],
    targets: [
        .target(
            name: "OMSCore",
            dependencies: [runtime, processSupport, pixels],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .target(name: "OMSDesign", dependencies: [runtime], swiftSettings: swiftSettings),
        // Studio's windows and timeline are linked only into the app, never the headless CLI.
        .target(
            name: "OMSStudioUI",
            dependencies: ["OMSCore", "OMSDesign", runtime, processSupport],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "OMSCapture",
            dependencies: ["OMSCore", "OMSDesign", runtime, processSupport, pixels],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "OMSUI",
            dependencies: ["OMSCore", "OMSDesign", runtime, processSupport, recognition, pixels, "KeyboardShortcuts"],
            resources: [.process("Resources")],
            // Also optimize the UI for size in Release builds outside Scripts/release.sh.
            swiftSettings: swiftSettings + [
                .defaultIsolation(MainActor.self),
                .unsafeFlags(["-Osize"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "OMSAnnotate",
            dependencies: ["OMSCore", "OMSDesign", runtime, processSupport],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "OMSRecording",
            dependencies: ["OMSCore", runtime, processSupport],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSCoreTests",
            dependencies: ["OMSCore", runtime, processSupport, pixels],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSDesignTests",
            dependencies: ["OMSDesign"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSOCRTests",
            dependencies: [recognition, pixels],
            resources: [.copy("Resources")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSAnnotateTests",
            dependencies: ["OMSAnnotate"],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "OMSCaptureTests",
            dependencies: ["OMSCapture"],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "OMSRecordingTests",
            dependencies: ["OMSRecording"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OMSStudioTests",
            dependencies: ["OMSCore", runtime, processSupport, "OMSRecording", "OMSStudioUI"],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "OMSUITests",
            dependencies: ["OMSUI", recognition, "OMSCapture"],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        // Quick Look starts and stops NSApplication in OMSUITests. Host native
        // keyboard and mouse interactions in a fresh process with its own key window.
        .testTarget(
            name: "OMSControlInteractionTests",
            dependencies: ["OMSUI", recognition, "OMSCore", runtime, processSupport],
            swiftSettings: swiftSettings + [.defaultIsolation(MainActor.self)]
        ),
    ]
)
