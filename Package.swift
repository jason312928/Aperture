// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Aperture",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Aperture", targets: ["Aperture"])],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
        .package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.7.3")
    ],
    targets: [
        .executableTarget(
            name: "Aperture",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "SwiftMath", package: "SwiftMath")
            ],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "ApertureTests", dependencies: ["Aperture", .product(name: "ZIPFoundation", package: "ZIPFoundation")])
    ]
)
