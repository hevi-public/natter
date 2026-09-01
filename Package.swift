// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "speechtest",
    platforms: [.macOS(.v26)],
    targets: [
        // Shared voice-chat pipeline: STT, TTS engines, claude session, ChatEngine.
        .target(
            name: "SpeechChatCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        // Command-line interface (speechtest voices/speak/transcribe/listen/chat).
        .executableTarget(
            name: "speechtest",
            dependencies: ["SpeechChatCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                // Embed Info.plist into the binary so TCC permission prompts
                // (microphone / speech recognition) work for an unbundled CLI tool.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        // Regression harness for issue #31 (runaway SwiftUI layout loop).
        // A target rather than a loose script so it cannot silently rot: it
        // mirrors ChatView's modifier stack, so it must keep compiling
        // alongside it. Run via scripts/verify-layout-loop.sh.
        .executableTarget(
            name: "LayoutLoopProbe",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        // SwiftUI app (macOS) over the same core.
        .executableTarget(
            name: "SpeechChatApp",
            dependencies: ["SpeechChatCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
    ]
)
