// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StellaFrontDoor",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "StellaFrontDoor", targets: ["StellaFrontDoor"])
    ],
    targets: [
        .target(name: "StellaFrontDoor"),
        .testTarget(name: "StellaFrontDoorTests", dependencies: ["StellaFrontDoor"])
    ]
)
