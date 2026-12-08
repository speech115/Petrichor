// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PetrichorCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "PetrichorCore",
            targets: ["PetrichorCore"]
        )
    ],
    targets: [
        .target(
            name: "PetrichorCore",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "PetrichorCoreTests",
            dependencies: ["PetrichorCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
