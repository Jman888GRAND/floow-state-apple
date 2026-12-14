// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FloowKit",
    platforms: [.iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "FloowKit", targets: ["FloowKit"]),
    ],
    targets: [
        .target(name: "FloowKit"),
        .testTarget(name: "FloowKitTests", dependencies: ["FloowKit"]),
    ]
)
