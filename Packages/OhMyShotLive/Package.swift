// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OhMyShotLive",
    platforms: [.macOS(.v15)],
    products: [.library(name: "OMSLive", targets: ["OMSLive"])],
    targets: [
        .target(name: "OMSLive"),
        .testTarget(name: "OMSLiveTests", dependencies: ["OMSLive"]),
    ]
)
