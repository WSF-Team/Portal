// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WatchSigningKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "WatchSigningKit", targets: ["WatchSigningKit"])
    ],
    targets: [
        .target(
            name: "WSKNativeCore",
            path: "Sources/WSKNativeCore",
            publicHeadersPath: "include"
        ),
        .target(
            name: "WatchSigningKit",
            dependencies: ["WSKNativeCore"],
            path: "Sources/WatchSigningKit"
        ),
        .testTarget(
            name: "WatchSigningKitTests",
            dependencies: ["WatchSigningKit", "WSKNativeCore"],
            path: "Tests/WatchSigningKitTests"
        )
    ]
)
