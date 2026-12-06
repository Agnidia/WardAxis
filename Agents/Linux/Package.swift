// swift-tools-version: 6.4

import PackageDescription

/// Placeholder for the Linux agent, planned after v1.0.0 (ADR 0034). It links every portable
/// package so scripts/portable-check.sh proves they still build and link on Linux.
let package = Package(
    name: "WardAxisAgentLinux",
    dependencies: [
        .package(path: "../../Packages/WardAxisCore"),
        .package(path: "../../Packages/WardAxisPolicy"),
        .package(path: "../../Packages/WardAxisDNS"),
        .package(path: "../../Packages/WardAxisFilter"),
        .package(path: "../../Packages/WardAxisTelemetry"),
        .package(path: "../../Packages/WardAxisManagement")
    ],
    targets: [
        .executableTarget(
            name: "WardAxisAgentLinux",
            dependencies: [
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                .product(name: "WardAxisDNS", package: "WardAxisDNS"),
                .product(name: "WardAxisDNSPolicy", package: "WardAxisDNS"),
                .product(name: "WardAxisFilter", package: "WardAxisFilter"),
                .product(name: "WardAxisTelemetry", package: "WardAxisTelemetry"),
                .product(name: "WardAxisManagement", package: "WardAxisManagement")
            ]
        )
    ]
)
