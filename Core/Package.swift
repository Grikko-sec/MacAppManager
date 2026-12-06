// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacAppManagerCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MacAppManagerCore", targets: ["MacAppManagerCore"]),
    ],
    targets: [
        .target(name: "MacAppManagerCore"),
        .testTarget(name: "MacAppManagerCoreTests", dependencies: ["MacAppManagerCore"]),
    ]
)
