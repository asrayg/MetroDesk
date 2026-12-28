// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MetroCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MetroCore", targets: ["MetroCore"]),
        .library(name: "MetroUI", targets: ["MetroUI"]),
    ],
    targets: [
        .target(name: "MetroCore", resources: [.process("Resources")]),
        .target(name: "MetroUI", dependencies: ["MetroCore"]),
        .executableTarget(name: "netgen", dependencies: ["MetroCore"]),
        .testTarget(name: "MetroCoreTests", dependencies: ["MetroCore", "MetroUI"]),
    ]
)
