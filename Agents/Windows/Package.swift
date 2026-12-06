// swift-tools-version: 6.4

import PackageDescription

/// Placeholder for the Windows agent, planned after v1.0.0 (ADR 0034). It links the packages
/// that are portable to Windows today; Filter, Telemetry and Management follow in the port phase.
let package = Package(
    name: "WardAxisAgentWindows",
    dependencies: [
        .package(path: "../../Packages/WardAxisCore"),
        .package(path: "../../Packages/WardAxisPolicy"),
        .package(path: "../../Packages/WardAxisDNS")
    ],
    targets: [
        .executableTarget(
            name: "WardAxisAgentWindows",
            dependencies: [
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                .product(name: "WardAxisDNS", package: "WardAxisDNS"),
                .product(name: "WardAxisDNSPolicy", package: "WardAxisDNS")
            ]
        )
    ]
)
