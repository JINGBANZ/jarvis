// swift-tools-version:6.0
import PackageDescription
import Foundation

// Keeps the pre-macOS 26 Apple Speech fallback buildable on a macOS 26 SDK. SwiftPM ignores
// environment-only manifest changes, so use a clean scratch path when toggling it.
let forceAppleSpeechFallback =
    ProcessInfo.processInfo.environment["JARVIS_FORCE_APPLE_SPEECH_FALLBACK"] == "1"
let liveE2ESettings: [SwiftSetting] = [.define("JARVIS_LIVE_E2E", .when(configuration: .debug))]
let jarvisAppSwiftSettings: [SwiftSetting] = liveE2ESettings + (forceAppleSpeechFallback
    ? [.define("JARVIS_FORCE_APPLE_SPEECH_FALLBACK")]
    : [])

let package = Package(
    name: "Jarvis",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.6"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
    ],
    targets: [
        // `.copy`, not `.process`: SkillCatalog enumerates the `<name>/SKILL.md` folders.
        .target(
            name: "JarvisCore", path: "server/Sources/JarvisCore", resources: [.copy("Resources/Skills")]),
        // The ordinary spawn seam is shared by production OS adapters and executable composition.
        .target(name: "JarvisProcess", path: "server/Sources/JarvisProcess"),
        .target(name: "JarvisTestProcesses", dependencies: ["JarvisProcess"], path: "server/Tests/Support/ProcessOwnership"),
        .target(name: "JarvisTestDisplay", path: "Tests/Support/TestDisplay"),
        .target(name: "JarvisTestHost", path: "Tests/Support/TestHost"),
        .target(name: "JarvisScenarioHarness", dependencies: ["JarvisCore", "JarvisBrainProviders", "JarvisProcess"], path: "Tests/Support/ScenarioHarness", resources: [.copy("Resources/test-providers.json")], swiftSettings: liveE2ESettings),
        .target(name: "JarvisBrainProviders", dependencies: ["JarvisCore", "JarvisProcess"], path: "server/Sources/JarvisBrainProviders"),
        .target(name: "JarvisEvaluation", dependencies: ["JarvisCore", "JarvisBrainProviders", "JarvisProcess"], path: "server/Sources/JarvisEvaluation"),
        .target(name: "JarvisOverlay", dependencies: ["JarvisCore"], path: "frontend/macos/Sources/JarvisOverlay"),
        .target(name: "JarvisScreenCapture", dependencies: ["JarvisCore", "JarvisProcess"], path: "frontend/macos/Sources/JarvisScreenCapture"),
        .target(
            name: "JarvisSession",
            dependencies: ["JarvisCore", "JarvisBrainProviders", "JarvisProcess", "CJarvisAECHeader"],
            path: "server/Sources/JarvisSession",
            // Prebuilt by scripts/build-vad.sh. `.process` would flatten the .mlmodelc directory.
            resources: [.copy("Resources/SileroVAD.mlmodelc")],
            swiftSettings: jarvisAppSwiftSettings
        ),
        // Only executables and tests may depend on a binary target. The universal build can't link one into
        // a library, so JarvisSession gets the header and JarvisApp links the binary.
        .systemLibrary(name: "CJarvisAECHeader", path: "server/Sources/CJarvisAECHeader"),
        .binaryTarget(
            name: "CJarvisAEC",
            url: "https://github.com/JINGBANZ/jarvis/releases/download/aec-v2.1.0/CJarvisAEC.xcframework.zip",
            checksum: "9ec3fde5773ac8e7204a62b3bf2d4fa1d5c41b496f37361ab07b0c8a0120e83c"
        ),
        .testTarget(name: "JarvisAECTests", dependencies: ["CJarvisAEC"], path: "frontend/macos/Tests/JarvisAECTests"),
        .executableTarget(
            name: "JarvisApp",
            dependencies: [
                "JarvisCore", "JarvisBrainProviders", "JarvisSession", "JarvisEvaluation", "JarvisOverlay",
                "JarvisScreenCapture", "JarvisProcess", "JarvisTestProcesses", "JarvisScenarioHarness", "CJarvisAEC",
                "JarvisTestDisplay",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "frontend/macos/Sources/JarvisApp",
            swiftSettings: jarvisAppSwiftSettings,
            // The packaging scripts embed Sparkle.framework in Contents/Frameworks.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .executableTarget(
            name: "JarvisReferenceHelper",
            dependencies: ["JarvisCore", "JarvisProcess", "JarvisTestProcesses", .product(name: "ZIPFoundation", package: "ZIPFoundation")],
            path: "server/Sources/JarvisReferenceHelper",
            swiftSettings: liveE2ESettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "EvalPrep",
            dependencies: ["JarvisEvaluation", "JarvisCore", "JarvisBrainProviders", "JarvisProcess", "JarvisTestProcesses"],
            path: "server/Sources/EvalPrep"
        ),
        .testTarget(
            name: "JarvisCoreTests",
            // The coaching parity harness composes the kernel with the real BrainAccessor.
            dependencies: ["JarvisCore", "JarvisBrainProviders"],
            path: "server/Tests/JarvisCoreTests"
        ),
        .testTarget(
            name: "JarvisBrainProvidersTests",
            dependencies: ["JarvisBrainProviders", "JarvisCore", "JarvisProcess", "JarvisTestProcesses"],
            path: "server/Tests/JarvisBrainProvidersTests"
        ),
        .testTarget(
            name: "JarvisEvaluationTests",
            dependencies: ["JarvisEvaluation", "JarvisCore", "JarvisBrainProviders", "JarvisTestProcesses", "JarvisProcess"],
            path: "server/Tests/JarvisEvaluationTests"
        ),
        .testTarget(
            name: "JarvisOverlayTests",
            dependencies: ["JarvisOverlay", "JarvisTestDisplay"],
            path: "frontend/macos/Tests/JarvisOverlayTests"
        ),
        .testTarget(
            name: "JarvisScreenCaptureTests",
            dependencies: ["JarvisScreenCapture", "JarvisCore", "JarvisProcess", "JarvisTestProcesses"],
            path: "frontend/macos/Tests/JarvisScreenCaptureTests"
        ),
        .testTarget(name: "JarvisScenarioHarnessTests", dependencies: ["JarvisScenarioHarness", "JarvisCore", "JarvisBrainProviders", "JarvisProcess"]),
        // The Gate compiles this target but never runs it; scripts/run-live-tests.sh does.
        .testTarget(
            name: "JarvisLiveTests",
            dependencies: ["JarvisCore", "JarvisBrainProviders", "JarvisEvaluation", "JarvisScenarioHarness", "JarvisTestProcesses", "JarvisProcess"],
            exclude: ["Fixtures", "Scenarios"]
        ),
        // Separate from JarvisCoreTests so that target stays Foundation-only.
        .testTarget(
            name: "JarvisViewerTests",
            dependencies: ["JarvisCore"],
            path: "frontend/macos/Tests/JarvisViewerTests"
        ),
    ]
)

// Swift Build creates a separate test product per target; each must register before discovery.
for target in package.targets where target.type == .test {
    target.dependencies.append("JarvisTestHost")
    target.linkerSettings = (target.linkerSettings ?? []) + [
        .unsafeFlags(["-Xlinker", "-u", "-Xlinker", "_jarvis_test_host_link"]),
    ]
}
