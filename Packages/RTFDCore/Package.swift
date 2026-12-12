// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RTFDCore",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .library(
            name: "RTFDCore",
            targets: ["RTFDCore"]
        )
    ],
    targets: [
        .target(
            name: "RTFDCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RTFDCoreTests",
            dependencies: ["RTFDCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
