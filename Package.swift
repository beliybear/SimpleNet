// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SimpleNet",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(name: "SimpleNet", targets: ["SimpleNet"])
    ],
    targets: [
        .target(name: "SimpleNet", path: "Sources")
    ]
)
