// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CZstd",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .library(
            name: "CZstd",
            targets: ["CZstd"]
        )
    ],
    targets: [
        .target(
            name: "CZstd",
            path: "Sources/CZstd",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        )
    ]
)
