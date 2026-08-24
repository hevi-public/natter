// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "speechtest",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "speechtest",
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
        )
    ]
)
