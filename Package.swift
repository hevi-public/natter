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
