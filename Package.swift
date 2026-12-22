// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sift", targets: ["Sift"]),
    ],
    targets: [
        .target(
            name: "SiftCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Sift",
            dependencies: ["SiftCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SiftCoreTests",
            dependencies: ["SiftCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
