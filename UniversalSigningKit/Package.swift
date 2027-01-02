// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UniversalSigningKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "UniversalSigningKit", targets: ["UniversalSigningKit"]),
        .library(name: "USKZsignEngine", targets: ["USKZsignEngine"]),
        .library(name: "IOSSigningKit", targets: ["IOSSigningKit"]),
        .library(name: "WatchSigningKit", targets: ["WatchSigningKit"]),
        .library(name: "TVSigningKit", targets: ["TVSigningKit"]),
        .library(name: "VisionSigningKit", targets: ["VisionSigningKit"]),
        .library(name: "DeviceConnectKit", targets: ["DeviceConnectKit"]),
        .library(name: "GuidedTutorialKit", targets: ["GuidedTutorialKit"]),
        .executable(name: "usk-zsign", targets: ["USKZsignCLI"])
    ],
    dependencies: [
        .package(name: "Zsign", path: "../Zsign")
    ],
    targets: [
        .target(
            name: "USKNativeCore",
            path: "Sources/USKNativeCore",
            publicHeadersPath: "include"
        ),
        .target(
            name: "UniversalSigningKit",
            dependencies: ["USKNativeCore"],
            path: "Sources/UniversalSigningKit"
        ),
        .target(
            name: "USKZsignEngine",
            dependencies: [
                "UniversalSigningKit",
                .product(name: "Zsign", package: "Zsign")
            ],
            path: "Sources/USKZsignEngine"
        ),
        .target(
            name: "IOSSigningKit",
            dependencies: ["UniversalSigningKit", "USKZsignEngine"],
            path: "Sources/IOSSigningKit"
        ),
        .target(
            name: "WatchSigningKit",
            dependencies: ["UniversalSigningKit", "USKZsignEngine"],
            path: "Sources/WatchSigningKit"
        ),
        .target(
            name: "TVSigningKit",
            dependencies: ["UniversalSigningKit", "USKZsignEngine"],
            path: "Sources/TVSigningKit"
        ),
        .target(
            name: "VisionSigningKit",
            dependencies: ["UniversalSigningKit", "USKZsignEngine"],
            path: "Sources/VisionSigningKit"
        ),
        .executableTarget(
            name: "USKZsignCLI",
            dependencies: [
                "UniversalSigningKit", "USKZsignEngine", "IOSSigningKit",
                "WatchSigningKit", "TVSigningKit", "VisionSigningKit"
            ],
            path: "Sources/USKZsignCLI"
        ),
        .target(
            name: "GuidedTutorialKit",
            dependencies: ["UniversalSigningKit"],
            path: "Sources/GuidedTutorialKit",
            resources: [.process("Resources")]
        ),
        .target(
            name: "DeviceConnectKit",
            dependencies: ["UniversalSigningKit", "WatchSigningKit", "GuidedTutorialKit"],
            path: "Sources/DeviceConnectKit"
        ),
        .testTarget(
            name: "UniversalSigningKitTests",
            dependencies: [
                "UniversalSigningKit", "USKZsignEngine", "USKNativeCore", "IOSSigningKit", "WatchSigningKit",
                "TVSigningKit", "VisionSigningKit", "DeviceConnectKit", "GuidedTutorialKit"
            ],
            path: "Tests/UniversalSigningKitTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
