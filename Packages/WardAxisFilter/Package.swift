// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    // Portable to Linux and Windows (ADR 0034); `platforms` binds only the Apple targets.
    name: "WardAxisFilter",
    // The provider runs on macOS only; the other platforms build so the multiplatform
    // app can link the package. The audit-token lookup is macOS only.
    platforms: [.macOS(.v26), .iOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "WardAxisFilter", targets: ["WardAxisFilter"])
    ],
    dependencies: [
        .package(path: "../WardAxisCore"),
        .package(path: "../WardAxisPolicy"),
        .package(path: "../WardAxisTelemetry")
    ],
    targets: [
        .target(
            name: "WardAxisFilter",
            dependencies: [
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                .product(name: "WardAxisTelemetry", package: "WardAxisTelemetry")
            ]
        ),
        .testTarget(
            name: "WardAxisFilterTests",
            dependencies: [
                "WardAxisFilter",
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy"),
                .product(name: "WardAxisPolicyTestSupport", package: "WardAxisPolicy")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
