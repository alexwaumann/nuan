// swift-tools-version: 6.2
// TranslateKit: all logic for the Nuan iPhone app, shared by the app and its share extension.
import PackageDescription

let package = Package(
    name: "TranslateKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        // Only so `swift test` can run the package tests on the Mac; the app is iPhone only.
        .macOS(.v26),
    ],
    products: [
        .library(name: "TranslateCore", targets: ["TranslateCore"]),
        .library(name: "TranslateGemini", targets: ["TranslateGemini"]),
        .library(name: "TranslateElevenLabs", targets: ["TranslateElevenLabs"]),
        .library(name: "TranslateStages", targets: ["TranslateStages"]),
        .library(name: "TranslateServerClient", targets: ["TranslateServerClient"]),
        .library(name: "TranslateStore", targets: ["TranslateStore"]),
        .library(name: "TranslateMedia", targets: ["TranslateMedia"]),
        .library(name: "TranslatePipeline", targets: ["TranslatePipeline"]),
        .library(name: "TranslateUI", targets: ["TranslateUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", "7.12.0"..<"8.0.0"),
    ],
    targets: [
        // MARK: Libraries

        .target(
            name: "TranslateCore",
            resources: [.copy("Resources/Schemas")]
        ),
        .target(
            name: "TranslateGemini",
            dependencies: ["TranslateCore"]
        ),
        .target(
            name: "TranslateElevenLabs",
            dependencies: ["TranslateCore"]
        ),
        // The stage logic shared with the server. Platform-neutral (also builds on Linux).
        .target(
            name: "TranslateStages",
            dependencies: ["TranslateCore"]
        ),
        // The client of Nuan's server (server/API.md): device keys, sessions, jobs, results.
        .target(
            name: "TranslateServerClient",
            dependencies: ["TranslateCore"]
        ),
        .target(
            name: "TranslateStore",
            dependencies: [
                "TranslateCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .target(
            name: "TranslateMedia",
            dependencies: ["TranslateCore"]
        ),
        .target(
            name: "TranslatePipeline",
            dependencies: [
                "TranslateCore", "TranslateStages", "TranslateServerClient", "TranslateStore", "TranslateMedia",
            ]
        ),
        .target(
            name: "TranslateUI",
            dependencies: ["TranslateCore", "TranslateStore", "TranslateMedia", "TranslatePipeline"]
        ),

        // MARK: Test support

        // Golden files (Fixtures/parity) and media samples (Fixtures/media), shared by every test target.
        .target(
            name: "TranslateTestSupport",
            dependencies: ["TranslateCore", "TranslateServerClient"],
            path: "Tests/Fixtures",
            resources: [.copy("parity"), .copy("media")]
        ),

        // MARK: Tests

        .testTarget(name: "TranslateCoreTests", dependencies: ["TranslateCore", "TranslateTestSupport"]),
        .testTarget(name: "TranslateGeminiTests", dependencies: ["TranslateGemini", "TranslateTestSupport"]),
        .testTarget(name: "TranslateElevenLabsTests", dependencies: ["TranslateElevenLabs", "TranslateTestSupport"]),
        .testTarget(name: "TranslateStagesTests", dependencies: ["TranslateStages", "TranslateGemini", "TranslateElevenLabs"]),
        .testTarget(name: "TranslateServerClientTests", dependencies: ["TranslateServerClient", "TranslateTestSupport"]),
        .testTarget(name: "TranslateStoreTests", dependencies: ["TranslateStore", "TranslateTestSupport"]),
        .testTarget(name: "TranslateMediaTests", dependencies: ["TranslateMedia", "TranslateTestSupport"]),
        .testTarget(name: "TranslatePipelineTests", dependencies: ["TranslatePipeline", "TranslateStages", "TranslateTestSupport"]),
        .testTarget(name: "TranslateUITests", dependencies: ["TranslateUI", "TranslateTestSupport"]),
    ]
)
