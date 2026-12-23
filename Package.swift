// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sourdine",
    platforms: [.macOS("14.4")],
    targets: [
        // Real-time sound, in C: shared by the driver and the app.
        .target(name: "SourdineAudio"),
        // The microphone apps listen to (Core Audio server plug-in). Built as a bundle by scripts/build.sh.
        .target(
            name: "SourdineDriver",
            dependencies: ["SourdineAudio"],
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("CoreFoundation")]
        ),
        // Decisions, rules, history, update checks: no audio, no interface.
        .target(name: "SourdineCore"),
        // Notes who sent a signal to stop the app.
        .target(name: "SourdineSignals"),
        .executableTarget(name: "Sourdine", dependencies: ["SourdineCore", "SourdineAudio", "SourdineDriver", "SourdineSignals"],
                          linkerSettings: [.linkedFramework("CoreMediaIO")]),
        // Starts Sourdine with your session and again if something stops it. Copied into the app by scripts/build.sh.
        .executableTarget(name: "SourdineKeeper", dependencies: ["SourdineCore"]),
        // A program that listens, to try Sourdine out. Not part of the app.
        .executableTarget(name: "FakeListener"),
        .testTarget(name: "SourdineAudioTests", dependencies: ["SourdineAudio", "SourdineDriver", "SourdineCore"]),
        .testTarget(name: "SourdineCoreTests", dependencies: ["SourdineCore"], resources: [.copy("Fixtures")]),
        // On a real Mac with a real microphone: SOURDINE_LIVE=1 swift test --filter SourdineLiveTests
        .testTarget(name: "SourdineLiveTests", dependencies: ["Sourdine", "FakeListener", "SourdineCore"]),
    ],
    swiftLanguageModes: [.v5]
)
