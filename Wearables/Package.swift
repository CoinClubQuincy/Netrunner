// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NetRunnerWearableUI",
    platforms: [.iOS(.v17), .watchOS(.v10), .visionOS(.v1), .macOS(.v14)],
    products: [.library(name: "NetRunnerWearableUI", targets: ["NetRunnerWearableUI"])],
    targets: [
        .target(name: "NetRunnerWearableUI"),
        .testTarget(name: "NetRunnerWearableUITests", dependencies: ["NetRunnerWearableUI"]),
    ]
)
