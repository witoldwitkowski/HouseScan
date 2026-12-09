// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HouseScanCore",
    platforms: [.iOS(.v26), .macOS(.v14)],
    products: [
        .library(name: "HouseScanCore", targets: ["HouseScanCore"]),
        .executable(name: "housescan-samples", targets: ["housescan-samples"]),
    ],
    targets: [
        .target(
            name: "HouseScanCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "housescan-samples",
            dependencies: ["HouseScanCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HouseScanCoreTests",
            dependencies: ["HouseScanCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
