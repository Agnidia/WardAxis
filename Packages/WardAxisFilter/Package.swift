// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "WardAxisFilter",
    // The provider runs on macOS only; the other platforms build so the multiplatform
    // app can share the vendor configuration key. The audit-token lookup is macOS only.
    platforms: [.macOS(.v26), .iOS(.v26), .tvOS(.v26)],
    products: [
        .library(name: "WardAxisFilter", targets: ["WardAxisFilter"])
    ],
    dependencies: [
        .package(path: "../WardAxisCore"),
        .package(path: "../WardAxisPolicy")
    ],
    targets: [
        .target(
            name: "WardAxisFilter",
            dependencies: [
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy")
            ]
        ),
        .testTarget(
            name: "WardAxisFilterTests",
            dependencies: [
                "WardAxisFilter",
                .product(name: "WardAxisCore", package: "WardAxisCore"),
                .product(name: "WardAxisPolicy", package: "WardAxisPolicy")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
