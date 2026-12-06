// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "WardAxisDNS",
    platforms: [.macOS(.v26), .iOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "WardAxisDNS", targets: ["WardAxisDNS"])
    ],
    dependencies: [
        .package(path: "../WardAxisCore")
    ],
    targets: [
        // No dependencies: the parser sits on a trust boundary and stays small enough to fuzz and audit.
        .target(name: "WardAxisDNS"),
        .testTarget(
            name: "WardAxisDNSTests",
            dependencies: [
                "WardAxisDNS",
                // SeededGenerator: one SplitMix64 for every seeded property test.
                .product(name: "WardAxisCoreSynthetic", package: "WardAxisCore")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
