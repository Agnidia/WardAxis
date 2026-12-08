// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    // Portable to Linux and Windows (ADR 0034); `platforms` binds only the Apple targets.
    name: "WardAxisDNS",
    platforms: [.macOS(.v26), .iOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "WardAxisDNS", targets: ["WardAxisDNS"]),
        // The domain policy decision of the DNS proxy. Kept out of `WardAxisDNS` so the
        // parser stays dependency-free.
        .library(name: "WardAxisDNSPolicy", targets: ["WardAxisDNSPolicy"])
    ],
    dependencies: [
        .package(path: "../WardAxisCore"),
        .package(path: "../WardAxisPolicy")
    ],
    targets: [
        // No dependencies: the parser sits on a trust boundary and stays small enough to fuzz and audit.
        .target(name: "WardAxisDNS"),
        .target(
            name: "WardAxisDNSPolicy",
            dependencies: [
                "WardAxisDNS",
                // No platform code: the application arrives resolved, so the tvOS tunnel reuses this target.
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                // The document size bound of the schema, which the policy store enforces.
                .product(name: "WardAxisCore", package: "WardAxisCore")
            ]
        ),
        .testTarget(
            name: "WardAxisDNSTests",
            dependencies: [
                "WardAxisDNS",
                // SeededGenerator: one SplitMix64 for every seeded property test.
                .product(name: "WardAxisCoreSynthetic", package: "WardAxisCore")
            ]
        ),
        .testTarget(
            name: "WardAxisDNSPolicyTests",
            dependencies: [
                "WardAxisDNSPolicy",
                "WardAxisDNS",
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                .product(name: "WardAxisPolicyTestSupport", package: "WardAxisPolicy")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
