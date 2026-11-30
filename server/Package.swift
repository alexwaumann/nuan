// swift-tools-version: 6.2
// Nuan's hosted server: holds the provider keys, runs the understand and render stages for
// registered devices, and keeps only encrypted results. Shares prompts, schemas and validation with
// the app through ../ios/TranslateKit.
import PackageDescription

let package = Package(
    name: "NuanServer",
    platforms: [
        // TranslateKit declares macOS 26 (for its own tests); Linux has no minimum.
        .macOS(.v26),
    ],
    products: [
        .executable(name: "nuan-server", targets: ["nuan-server"]),
    ],
    dependencies: [
        .package(path: "../ios/TranslateKit"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.115.0"),
        .package(url: "https://github.com/vapor/fluent.git", from: "4.12.0"),
        .package(url: "https://github.com/vapor/fluent-sqlite-driver.git", from: "4.8.0"),
        .package(url: "https://github.com/vapor/fluent-postgres-driver.git", from: "2.10.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.10.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "NuanServer",
            dependencies: [
                .product(name: "TranslateCore", package: "TranslateKit"),
                .product(name: "TranslateStages", package: "TranslateKit"),
                .product(name: "TranslateGemini", package: "TranslateKit"),
                .product(name: "TranslateElevenLabs", package: "TranslateKit"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "FluentPostgresDriver", package: "fluent-postgres-driver"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .executableTarget(
            name: "nuan-server",
            dependencies: ["NuanServer", .product(name: "Vapor", package: "vapor")]
        ),
        .testTarget(
            name: "NuanServerTests",
            dependencies: [
                "NuanServer",
                .product(name: "VaporTesting", package: "vapor"),
            ]
        ),
    ]
)
