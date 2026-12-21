// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Windows",
    targets: [
        .target(name: "Windows"),
        .testTarget(name: "WindowsTests", dependencies: ["Windows"])
    ]
)
