// swift-tools-version:6.0
import PackageDescription

// Builds the backend on Linux. macOS builds the same sources from the root manifest.
// The package name is part of the resource folder `JarvisResourceBundle` looks up.
let package = Package(
    name: "Jarvis",
    products: [.executable(name: "jarvis-server", targets: ["JarvisServer"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.15.1"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.97.1"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.36.1"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.21.1"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
    ],
    targets: [
        .target(name: "JarvisCore", resources: [.copy("Resources/Skills")]),
        .target(name: "JarvisProcess"),
        .target(name: "JarvisTestProcesses", dependencies: ["JarvisProcess"], path: "Tests/Support/ProcessOwnership"),
        .target(
            name: "JarvisBrainProviders",
            dependencies: ["JarvisCore", "JarvisProcess", .product(name: "Crypto", package: "swift-crypto")]),
        .target(name: "JarvisEvaluation", dependencies: ["JarvisCore", "JarvisBrainProviders", "JarvisProcess"]),
        // Needs libwebrtc-audio-processing-dev. Not found through pkg-config, because SwiftPM would then print
        // the thousands of repeated flags it skips.
        .target(
            name: "CJarvisAEC",
            cxxSettings: [.unsafeFlags(["-I/usr/include/webrtc-audio-processing-1"])],
            linkerSettings: [
                .linkedLibrary("webrtc-audio-processing-1"), .linkedLibrary("absl_bad_optional_access"),
                .linkedLibrary("absl_string_view"), .linkedLibrary("absl_throw_delegate"),
            ]),
        .target(
            name: "JarvisSession",
            dependencies: [
                "JarvisCore", "JarvisBrainProviders", "JarvisProcess", "CJarvisAEC",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            resources: [.copy("Resources/SileroVAD.mlmodelc")],
            // Unoptimized, the voice detector falls behind live audio.
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(
            name: "JarvisServer",
            dependencies: [
                "JarvisCore", "JarvisBrainProviders", "JarvisProcess", "JarvisSession",
                .product(name: "Hummingbird", package: "hummingbird"),
            ]),
        .systemLibrary(name: "SQLite3"),
        .systemLibrary(name: "CStatx"),
        .executableTarget(
            name: "JarvisReferenceHelper",
            dependencies: [
                "JarvisCore", "JarvisProcess", "JarvisTestProcesses", "SQLite3", "CStatx",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            swiftSettings: [.define("JARVIS_LIVE_E2E", .when(configuration: .debug))]),
        .testTarget(name: "JarvisCoreTests", dependencies: ["JarvisCore", "JarvisBrainProviders"]),
        .testTarget(
            name: "JarvisBrainProvidersTests",
            dependencies: ["JarvisBrainProviders", "JarvisCore", "JarvisProcess", "JarvisTestProcesses"]),
        .testTarget(
            name: "JarvisEvaluationTests",
            dependencies: ["JarvisEvaluation", "JarvisCore", "JarvisBrainProviders", "JarvisTestProcesses", "JarvisProcess"]),
        .target(
            name: "JarvisFakeProvider",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ],
            path: "Tests/Support/FakeProvider"),
        .testTarget(
            name: "JarvisSessionTests",
            dependencies: [
                "JarvisSession", "JarvisCore", "JarvisFakeProvider",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]),
        .testTarget(
            name: "JarvisServerTests",
            dependencies: [
                "JarvisServer", "JarvisSession", "JarvisCore",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]),
    ],
    cxxLanguageStandard: .cxx17
)
