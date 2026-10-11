// swift-tools-version: 6.2
import PackageDescription

/// The three modules every Natter* module may import (plan §1.2).
let shared: [Target.Dependency] = ["NatterSupport", "NatterProtocol", "NatterTrace"]

/// One Natter* library target: Swift 6, warnings are errors.
func natterTarget(_ name: String, dependencies: [Target.Dependency] = []) -> Target {
    .target(
        name: name,
        dependencies: dependencies,
        swiftSettings: [
            .swiftLanguageMode(.v6),
            .treatAllWarnings(as: .error),
        ]
    )
}

let package = Package(
    name: "natter",
    platforms: [.macOS(.v26)],
    // No `products:` on purpose, which is also why the target names ARE the
    // binary names: `.build/<config>/natter`, `NatterApp`, `LayoutLoopProbe`.
    //
    // PR 8.2 first declared `.executable(name: "Natter", targets: ["NatterApp"])`
    // beside `.executable(name: "natter", targets: ["natter"])`, per plan §3 item
    // 8.2's "product `Natter`". That does not work on a Mac: the default APFS
    // volume is case-INSENSITIVE, so `.build/debug/Natter` and
    // `.build/debug/natter` are one file (verified 2026-09-13 — both paths
    // reported inode 245045201, and the CLI, built second, had silently replaced
    // the app binary). `make-app.sh` would then have copied the 5.7 MB CLI into
    // `dist/Natter.app/Contents/MacOS/Natter` and the bundle would have launched
    // a command-line tool with no window.
    //
    // The app does not need a SwiftPM product called `Natter` anyway: the name a
    // user sees is the BUNDLE's — `dist/Natter.app`, `CFBundleExecutable`
    // `Natter` — and `make-app.sh` has always renamed the binary as it copied it.
    // So the capitalised name exists only inside the bundle, where nothing else
    // shares its directory.
    targets: [
        // The composition layer, and the only place a server object and a client
        // object coexist (plan §1.2: "app: NatterApp, natter — the only places a
        // server and a client object coexist"; §1.1's NatterApp/natter rows).
        //
        // It replaced `SpeechChatCore` in PR 8.1, which is the same move in two
        // steps: the façade's typealias files and `ChatConfig`'s flat accessors were
        // all that target still had for a caller to import, and they are gone, so
        // what is left is `actor VoiceSession` — the host of the single event loop —
        // plus the three things only a host can be handed (`ChatConfig`,
        // `PipelineBackends`' harness half, `InProcessComposition.make`).
        //
        // Why this is a target of its own and not part of NatterClient, which plan
        // §1.6 nominates for the host actor: the host APPLIES
        // `[ConversationEffect]` and `[ApprovalEffect]` as well as `[ClientEffect]`,
        // so it names the server's effect vocabulary in three exhaustive switches.
        // A client module may not import NatterConversation or NatterApprovals
        // (§1.2), so the host is a both-halves module by construction — see ADR 0012.
        // Only the executables and their test targets may depend on it.
        //
        // Swift 6 with warnings as errors, like every other `Natter*` target: the
        // move off `.v5` is the Swift 6 ratchet reaching the last ~1,000 lines of
        // the old monolith (ADR 0004).
        // Edges listed in architecture/modules.json. NatterAudio, NatterUtterance
        // and NatterVoiceGate were imported here through NatterClient and are
        // declared since 2026-09-24, when every import became a direct edge
        // (scripts/check-architecture.py rule 7).
        // NatterDisplay added 2026-09-28 (ADR 0018, natter#202 phase B):
        // VoiceSession.init builds a DisplayChannel and starts its
        // DisplaySocketServer; stopInternal tears it down.
        .target(
            name: "NatterComposition",
            dependencies: [
                "NatterSupport", "NatterProtocol", "NatterTrace",
                "NatterAgent", "NatterApprovals", "NatterConversation", "NatterServer",
                "NatterClient", "NatterCues", "NatterSpeech",
                "NatterAudio", "NatterUtterance", "NatterVoiceGate", "NatterDisplay",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error),
            ]
        ),
        // Command-line interface (natter voices/speak/transcribe/listen/chat);
        // `speechtest` until PR 8.2 renamed it, with scripts/speechtest kept as a
        // shim for one release.
        // NatterSpeech added in PR 4.1 (plan §3 Phase 4): ModernSTT.swift,
        // ClassicSTT.swift and TTS.swift call `makeTranscriber`,
        // `ensureMicrophoneAuthorization`, `bestFemaleVoice`, `renderToFile`
        // and `LocalTTS.speak` directly. Since PR 8.1 the rest of what this
        // target used to reach through `SpeechChatCore`'s typealias files is
        // imported from the module that declares it — NatterProtocol for the wire
        // types, NatterApprovals for the rule store and the narration preview,
        // NatterSupport for `CLIError`, NatterComposition for `VoiceSession` and
        // `ChatConfig`. NatterTrace added in PR 8.5 for `natter trace`
        // (validate/query/timeline/stats/kinds/convert-legacy, verification
        // design §2.5): that subcommand's own code (TraceCommand.swift) touches
        // only NatterTrace + NatterSupport + NatterProtocol, deliberately not
        // NatterComposition, so a probe can read a trace without the engine.
        // NatterCanvas added 2026-10-03 (ADR 0019, natter#206 phase A) for
        // `natter canvas-check` (scripts/verify-canvas.sh): the two
        // containment checks that need a real local listener or a runaway
        // page. That subcommand touches only NatterCanvas.
        .executableTarget(
            name: "natter",
            dependencies: [
                "NatterComposition", "NatterProtocol", "NatterApprovals", "NatterSupport",
                "NatterSpeech", "NatterTrace", "NatterCanvas",
            ],
            // natter#264 added this README without excluding it, which added an
            // "unhandled file" warning; `scripts/check-warnings.sh` found it
            // (natter#268, 2026-10-11).
            exclude: ["README.md"],
            // The one target still on `legacyV5` after PR 8.2, and the only one
            // whose rename did NOT come with the Swift 6 flip: under `.v6` this
            // target produces three `SendingRisksDataRace` errors —
            // `ClassicSTT.swift:86` (`SFSpeechRecognitionResult` out of the
            // recognition callback), `ClassicSTT.swift:96` (the `Task.detached`
            // closure that tears the mic tap down) and `Chat.swift:114` (the
            // `BargeInMode` handed to the key handler) — plus a mutable
            // `onFinish` on a `Sendable` `SpeakDelegate` (`TTS.swift:95`). Every
            // one of them is a real finding in live AVFoundation/Speech callback
            // code that cannot be exercised on a Mac with no audio, and none is
            // fixable without either a `Mutex` box or an unsafe opt-out, which
            // ADR 0004 budgets deliberately rather than by accident. So they stay
            // visible as a v5 target rather than silenced — the owner decides
            // whether the fix belongs in a PR of its own.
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
        // The transcript scroll view's FOLLOW/UNPIN modifier stack (plan §3 PR
        // 7.3), extracted so `LayoutLoopProbe` composes the SAME view instead of
        // hand-maintaining a mirrored copy that can drift from it silently. A
        // plain library target rather than a `Natter*` one: it is pure SwiftUI
        // (no wire types, no ChatEngine), which is also why PR 8.2 could take it
        // off `legacyV5` for free — under `.v6` it produces no diagnostic at all.
        // It keeps its name (nothing about it is product identity) and stays a
        // separate target because an executable target cannot safely depend on ANOTHER
        // executable target (the `@main` in each would collide at link time),
        // which is why this is its own target instead of NatterApp
        // exporting the type to the probe directly.
        .target(
            name: "TranscriptViewKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The Changes window's diff (ADR 0017): a line diff over the standard
        // library's `CollectionDifference`, and the SwiftUI view that renders it.
        // A plain library for the same reasons as `TranscriptViewKit` — pure
        // SwiftUI, no wire types (the app maps `FileEdit` onto `DiffHunk`) — and
        // its own target so the diff walk can be tested, which it could not be
        // inside the NatterApp executable.
        // 2026-10-03 (natter#214): the SwiftUI view is retired; the Display
        // window renders diffs with the canvas `diff` template (ADR 0019 item
        // 5). What stays is Foundation only: `LineDiff`, `UnifiedDiff`,
        // `FileDiff`, `DiffHunk`. The name stays, so no edge moves.
        .target(
            name: "DiffViewKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Regression harness for issue #31 (runaway SwiftUI layout loop).
        // A target rather than a loose script so it cannot silently rot: since
        // PR 7.3 it composes `TranscriptViewKit.TranscriptView` for its `fixed`
        // mode — the same view ChatView uses — so the two cannot drift apart on
        // the part of the modifier stack that matters; `PROBE_MODE=buggy` (the
        // pre-#32 shape, kept as a control) stays a probe-local, clearly-marked
        // copy, because the shared view has no reason ever to reproduce it. Run
        // via scripts/verify-layout-loop.sh.
        // Swift 6 since PR 8.2, like `TranscriptViewKit`: the flip cost nothing
        // (zero diagnostics), so the ratchet took it even though the rename did
        // not touch this target's name.
        .executableTarget(
            name: "LayoutLoopProbe",
            dependencies: ["TranscriptViewKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // SwiftUI app (macOS) over the same core. NatterSpeech added in PR
        // 4.4 (plan §3 Phase 4): SettingsSheet's TTS-engine picker and the
        // persisted record's mapping onto a `ChatConfig` (ChatStore.swift, PR
        // 7.4b) both need the `TTSEngine` enum directly.
        // NatterPersistence added in PR 7.4: `ChatStore` and `PreferencesStore`
        // are wrappers over `JSONFileStore<T>`, and the persisted conversation
        // record itself (`Conversation`, `TitleSource`,
        // `ConversationConfigRecord`) lives there.
        // Since PR 8.1 the façade's typealias files are gone, so each type is
        // imported from the module that declares it: NatterProtocol (the wire
        // types), NatterClient (`ClientViewState`, `ConversationViewModel`,
        // `ClientAudioConfig`, `EngineLifecycleCoordinator`), NatterApprovals
        // (`PermissionRuleStore`, `ApprovalResolved`), NatterAgent (`ChatTitler`)
        // and NatterComposition (`VoiceSession`, `ChatConfig`, `EngineFinalState`,
        // `InProcessComposition`).
        //
        // `SpeechChatApp` until PR 8.2, which renamed it and flipped it to Swift
        // 6 in the same change — the rename is what forced the question, since
        // `scripts/check-architecture.py`'s ratchet requires every target matching
        // `Natter*` to be `.v6`, and the answer was free: zero errors. Warnings
        // are NOT errors here, unlike every `Natter*` library: three remain, all
        // in `EventLoopWaker.swift`'s watchdog thread (MainActor-isolated `NSApp`
        // and `postEvent` reached from a `Thread` body), and that thread is
        // the freeze family's medicine (MainActor jobs starving while the main
        // thread is parked waiting for input; `docs/archive/DEBUGGING-HANDOFF.md`
        // rounds 5–14) — fixing it means reasoning about what may run off the
        // main actor mid-freeze, not adding an annotation. Left as warnings on
        // purpose so the next person sees them. (Until 2026-09-24 this said
        // "issue #31/#32's medicine"; #31/#32 was the layout-loop crash, a
        // different bug — see `Sources/NatterApp/README.md`.)
        .executableTarget(
            name: "NatterApp",
            dependencies: [
                "NatterComposition", "NatterProtocol", "NatterClient", "NatterApprovals",
                "NatterAgent", "NatterSpeech", "NatterPersistence", "TranscriptViewKit",
                // Imported since before 2026-09-24, declared since then (rule 7).
                "NatterSupport",
                // The Changes window (ADR 0017).
                "DiffViewKit",
                // The Display window's canvas tabs (ADR 0019, natter#206 phase B,
                // 2026-10-03).
                "NatterCanvas",
                // The style-role tokens (ADR 0022, 2026-10-10): StatusCapsule and
                // ApprovalCardView take their look from it.
                "NatterStyle",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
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

        // ------------------------------------------------------------------
        // Target module structure (docs/design/2026-09-12-rearchitecture-plan.md
        // §1.1). Laid out as EMPTY Swift 6 targets first so the dependency
        // graph is enforced by scripts/check-architecture.py before any code
        // moves in. Every Natter* target is warnings-as-errors.
        // ------------------------------------------------------------------
        // shared
        natterTarget("NatterSupport"),
        // NatterProtocol → NatterSupport since PR 6.3: `ApprovalVoiceAnswer` (the
        // ≤4-word classifier of spoken yes/no/always) moved into the
        // Foundation-only leaf so the CLIENT can classify an utterance where it
        // hears it, and the mapping onto `PermissionDecision` stayed here, next to
        // the type it produces (PermissionWireTypes.swift). The alternative was the
        // word lists existing twice, once per side of the seam — ADR 0010's
        // amendment of 2026-09-13. The graph stays acyclic: NatterSupport has no
        // dependencies.
        natterTarget("NatterProtocol", dependencies: ["NatterSupport"]),
        natterTarget("NatterTrace", dependencies: ["NatterSupport", "NatterProtocol"]),
        // server
        natterTarget("NatterAgent", dependencies: shared),
        // NatterApprovals → NatterPersistence since PR 7.4: `PermissionRuleStore`'s
        // on-disk half is `JSONFileStore<PermissionRuleFile>` now, which is the
        // split plan §1.1 asked for and PR 5.1 deferred. The edge points this way
        // (rather than the rule store moving wholesale into NatterPersistence)
        // because PR 5.1 decided the RULES belong beside the rest of the approval
        // logic; NatterPersistence imports only the three shared leaves, so the
        // graph stays acyclic.
        natterTarget("NatterApprovals", dependencies: shared + ["NatterPersistence"]),
        natterTarget("NatterConversation", dependencies: shared + ["NatterAgent", "NatterApprovals"]),
        natterTarget("NatterPersistence", dependencies: shared),
        natterTarget("NatterServer", dependencies: shared + [
            "NatterConversation", "NatterPersistence", "NatterApprovals", "NatterAgent",
        ]),
        // The agent-driven display channel (ADR 0018, natter#202 phase A): the
        // socket server/client, the token and the stdio MCP server logic. Its
        // own leaf, not `shared` (which pulls in NatterTrace) — the ADR
        // itself sets its allowed edges to NatterProtocol and NatterSupport
        // only (architecture/modules.json), and NatterTrace is not on that
        // list. Never touch `shared` for this target without re-reading the
        // ADR's architecture-gate requirement.
        natterTarget("NatterDisplay", dependencies: ["NatterSupport", "NatterProtocol"]),
        // The stateless executable the CLI launches over `--mcp-config`
        // (`--allowedTools mcp__natter-display`, never `--strict-mcp-config`
        // — see `NatterAgent/ClaudeCLIHarness.swift`). Lowercase, like
        // `natter`: its `main` reads NATTER_DISPLAY_SOCKET/NATTER_DISPLAY_TOKEN
        // from the process environment, which check-architecture.py's rule 6
        // only walks `Sources/Natter*` for — the same reason `natter`'s own
        // main is unlisted there. No product declaration (see the comment atop
        // this file on why not): the binary lands at
        // `.build/<config>/natter-display-mcp` by target name alone. New
        // target, so Swift 6 like every other one here (rule 3 defaults new
        // targets to `.v6`; only `natter` is grandfathered onto legacyV5).
        .executableTarget(
            name: "natter-display-mcp",
            dependencies: ["NatterDisplay", "NatterSupport", "NatterProtocol"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error),
            ]
        ),
        // The page-facing half of the display canvas (ADR 0019 item 7,
        // natter#206 phase A, 2026-10-03): the `natter-canvas:` scheme
        // handler, the content rule list, the CSP, the bridges, the guarded
        // private WebKit switches and the bundled kit. Edges NatterProtocol
        // and NatterSupport only — not `shared`, for the same reason as
        // NatterDisplay — and a forbidden pair with NatterApprovals
        // (architecture/modules.json). The kit is copied verbatim
        // (`.copy`), so its directory layout is what the scheme handler
        // serves; `make-app.sh` copies the same directory into the app.
        .target(
            name: "NatterCanvas",
            dependencies: ["NatterSupport", "NatterProtocol"],
            exclude: ["README.md"],
            resources: [.copy("Resources/DisplayKit")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error),
            ],
            linkerSettings: [.linkedFramework("WebKit")]
        ),
        // The style-role token system (ADR 0022, 2026-10-10): intent x emphasis x role
        // resolved to plain data, the symbol registry, and the one SwiftUI adapter that
        // turns a resolved style into modifiers. A leaf with no edges (SwiftUI is a
        // system framework, not a package target), so it imports no wire type and the
        // app maps its own vocabulary onto it.
        // It is a `Natter*` name and not a `*Kit` one (cf. `TranscriptViewKit`,
        // `DiffViewKit`, which carry no product identity): what it holds IS product
        // identity, the app's look. So it is Swift 6 with warnings as errors from the
        // first line. `README.md` is excluded so the build keeps the warning set it had
        // (SwiftPM warns about every unhandled file in a target directory).
        .target(
            name: "NatterStyle",
            exclude: ["README.md"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error),
            ]
        ),
        // client
        natterTarget("NatterAudio", dependencies: shared),
        natterTarget("NatterVoiceGate", dependencies: shared),
        natterTarget("NatterUtterance", dependencies: shared),
        natterTarget("NatterSpeech", dependencies: shared),
        natterTarget("NatterCues", dependencies: shared),
        natterTarget("NatterClient", dependencies: shared + [
            "NatterAudio", "NatterVoiceGate", "NatterUtterance", "NatterSpeech", "NatterCues",
        ]),
        // test support: a regular library (test targets cannot depend on each
        // other). No product target may depend on it — the check enforces it.
        // Depends on NatterAgent and NatterSpeech since PR 0.6 so its fakes
        // (ScriptedHarness, ScriptedSpeechSource) can conform to the protocols
        // they stand in for; NatterCues since PR 1.2 for RecordingCuePlayer.
        // NatterAudio for ScriptedAudioBackend (AudioBackend, MicGateReading,
        // AudioGraphReport), imported since PR 3.1 but declared only since
        // 2026-09-22: the native build's single test bundle linked NatterAudio
        // in anyway; Swift Build links each test target alone and failed.
        natterTarget("NatterTestSupport", dependencies: shared + [
            "NatterAgent", "NatterSpeech", "NatterCues", "NatterAudio",
        ]),

        // Characterization tests (plan Phase 0.1): pin today's pure functions
        // in SpeechChatCore and what is now NatterApp before anything moves. The
        // only test target allowed to depend on the legacy targets — see
        // "testExtra" in architecture/modules.json.
        // NatterSupport: TraceConfig path rules (PR 0.3); clock/tick seams (0.4).
        // NatterProtocol added in PR 6.3: `ApprovalVoiceAnswerTests` moved here with
        // the classifier and asserts the decision each answer maps to, which is
        // NatterProtocol's `PermissionDecision` (modules.json testExtra).
        .testTarget(
            name: "NatterSupportTests",
            dependencies: ["NatterSupport", "NatterProtocol", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterProtocol (PR 2.1): Codable round trips for every moved
        // wire-level type and every identity newtype, Seq/SessionSeq
        // ordering, PermissionDecision's persisted raw values.
        .testTarget(
            name: "NatterProtocolTests",
            dependencies: ["NatterProtocol", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterAgent (PR 2.2): the moved `parse(line:)` fixtures and the
        // `restrictionArguments` security goldens (both from the
        // characterization target), `LineSplitter`, the launch-spec → argv
        // golden, and the process lifecycle against a stand-in subprocess.
        // NatterProtocol for `CapabilityLevel`/`PermissionAsk` (modules.json
        // testExtra).
        .testTarget(
            name: "NatterAgentTests",
            dependencies: ["NatterAgent", "NatterProtocol", "NatterTestSupport"],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterTrace: the legacy-line formatter against real trace lines,
        // JSONL round trip, sink behaviour, `natter trace`'s own pure functions
        // (TraceValidation/TraceStats/TraceQuery/LegacyConverter, PR 8.5).
        // scripts/check-log-vocabulary.sh, retired in the same PR, used to pin
        // the grep vocabulary of scripts/verify-*.sh against a fixture here;
        // the probes read typed JSONL now (CONVENTIONS.md §5).
        .testTarget(
            name: "NatterTraceTests",
            // NatterSupport for ManualClock (exact recorder stamps); listed in
            // modules.json testExtra.
            dependencies: ["NatterTrace", "NatterSupport", "NatterTestSupport"],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterAudio: NullAudioBackend's playback wait honours the epoch check (PR 0.6).
        .testTarget(
            name: "NatterAudioTests",
            dependencies: ["NatterAudio", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterDisplay (ADR 0018, natter#202 phase A): the token's
        // constant-time comparison, the socket's mode-0600 and stale-socket
        // rules, the codec round trip, and DisplayMCPServer fed the captured
        // CLI 2.1.274 fixture lines. `.security`-tagged rows cover the
        // unauthorized-request refusal (Tags.swift, same pattern as every
        // other test target that needs the tag).
        .testTarget(
            name: "NatterDisplayTests",
            dependencies: ["NatterDisplay", "NatterSupport", "NatterProtocol"],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterCanvas (ADR 0019, natter#206 phase A, 2026-10-03): kit path
        // confinement, status validation, the vendored-file checksums, and
        // WKWebView containment tests that run under `swift test` with no
        // NSApplication and, except the media-capture test (an offscreen
        // window, because WebKit never asks the delegate for a hidden page,
        // measured 2026-10-03), no window (they wait with `await`, never by
        // pumping RunLoop.main — docs/design/2026-09-29-canvas-spike-results.md
        // check 6). Measured on a machine with Xcode only.
        // NatterProtocol since natter#206 phase B (2026-10-03): JSONValue, the
        // bridge's argument type, moved there from NatterCanvas (rule 7).
        .testTarget(
            name: "NatterCanvasTests",
            dependencies: ["NatterCanvas", "NatterProtocol"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterStyle (ADR 0022, 2026-10-10): the resolver's rules (defaults, same-axis
        // conflicts, downgrades, order independence), the tint table, each status's and
        // the card's exact spec, and the symbol registry checked against the symbols the
        // OS ships. Pure data, so no window and no rendering; the pixel proof of the two
        // migrated views is a scratch render, recorded in the PR body.
        .testTarget(
            name: "NatterStyleTests",
            dependencies: ["NatterStyle"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterSpeech: NullSynthesizer writes a decodable silent WAV (PR 0.6).
        // NatterProtocol/NatterSupport since natter#204 (2026-09-28):
        // SpeechPipelineSignalTests names SpeechID and Epoch directly (rule 7).
        .testTarget(
            name: "NatterSpeechTests",
            // NatterSupport for ManualClock/Epoch and NatterProtocol for
            // SpeechType (SpeechPipelineTimingTests, natter#191); listed in
            // modules.json testExtra.
            dependencies: ["NatterSpeech", "NatterSupport", "NatterProtocol", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterCues: the Earcons cue table (characterization, so a retune is
        // a deliberate diff), RecordingCuePlayer's recording order (PR 1.2), and
        // since PR 1.3 the two cue schedulers — the Swift twin of
        // verify-thinking.sh, driven by NatterSupport's ManualClock (listed in
        // modules.json testExtra) so a 45 s escalation costs no wall time.
        .testTarget(
            name: "NatterCuesTests",
            dependencies: ["NatterCues", "NatterTestSupport", "NatterSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterUtterance (PR 3.2): the dedup/backchannel characterization
        // tests moved here from NatterCharacterizationTests's DedupTests.swift
        // (pinned against ChatEngine before the move; now pinned against
        // `UtteranceAssembler` directly), plus accumulate/takeUtterance/
        // continuation-restore coverage.
        .testTarget(
            name: "NatterUtteranceTests",
            dependencies: ["NatterUtterance", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterVoiceGate (PR 3.3): percentile, recalibrateVoiceThreshold
        // (the >=60 samples rule, geometric mean, energyInformative flip),
        // currentVoiceThreshold's mode selection, and the endpoint arbiter's
        // four text-idle x voice-quiet/overruled combinations, plus the
        // gated-flush decision's four reasons — all pure, no clock needed
        // since every reducer takes `now` explicitly.
        .testTarget(
            name: "NatterVoiceGateTests",
            dependencies: ["NatterVoiceGate", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterApprovals (PR 5.1): the narration-template table (all 18 rows
        // of scripts/verify-narration.sh), the #46 risk-clause and anchor
        // security tests and the voice-answer parser tests, all moved here with
        // the code they pin; plus since PR 5.2 the `ApprovalQueue` state
        // machine's #81 properties. NatterProtocol for `PermissionAsk` and
        // NatterAgent for `ClaudePermissionRequest` — the fixture rows are
        // `can_use_tool` input objects and the test builds the ask exactly as
        // `natter narrate` does, so it reads them the same way (both listed
        // in modules.json testExtra).
        .testTarget(
            name: "NatterApprovalsTests",
            dependencies: [
                "NatterApprovals", "NatterProtocol", "NatterAgent", "NatterTestSupport",
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterPersistence (PR 7.4): `JSONFileStore<T>` — a missing and a
        // corrupt file each yielding nil plus a diagnostic, N scheduled saves
        // coalescing into ONE write, the atomic write leaving no partial or temp
        // file behind, and a byte-level golden pinning the encoder settings so
        // the three existing files on the owner's machine keep their shape. Since
        // PR 7.4b also the persisted conversation record: the pre-ADR-0011 key
        // layout decoding unchanged, and re-encoding byte-identically.
        // NatterProtocol for `ChatTurn`/`ConversationConfig`, which the record is
        // built from (modules.json testExtra).
        // DiffViewKit (ADR 0017): the unified-diff walk over
        // `CollectionDifference` — line numbering, removals before additions,
        // and the trailing-newline rule.
        .testTarget(
            name: "DiffViewKitTests",
            dependencies: ["DiffViewKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "NatterPersistenceTests",
            dependencies: ["NatterPersistence", "NatterProtocol", "NatterTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterConversation (PR 5.3): the transition table from
        // docs/design/2026-09-12-target-architecture.md §D.2 as parameterised
        // rows, the deny-all-before-interrupt ordering, the interrupt-ack
        // accounting, continuation withdrawal, and the structural "no effect
        // requires an await" guard ADR 0009 trades a per-conversation actor for.
        // NatterAgent for `HarnessEvent` and NatterApprovals for
        // `DecisionInput`/`ApprovalEffect`, both of which the reducer's own
        // vocabulary is made of (modules.json testExtra).
        .testTarget(
            name: "NatterConversationTests",
            dependencies: [
                "NatterConversation", "NatterProtocol", "NatterAgent", "NatterApprovals",
                "NatterTestSupport",
            ],
            // Not resources, for the same reason as NatterReplayTests: a golden is
            // read (and with NATTER_UPDATE_GOLDENS written) through `#filePath` in
            // the source tree, so a copy in .build would be the wrong file.
            exclude: ["Goldens"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterServer (PR 6.1): the `LeaseTable` rows plan §2 names (one holder,
        // refuse without takeover, takeover, expiry frees and broadcasts, renew
        // extends, release), idempotency (same `MessageID` twice → one reducer
        // event, cached ack), replay-from-cursor inside the ring, the snapshot
        // fallback's `Projection(from: snapshot) == Projection(replaying: history)`
        // equivalence, and the `.security` row for a spoken decision from a
        // non-holder. NatterProtocol for the envelopes/lease/`Projection`,
        // NatterConversation for `ConversationState`/`SpeechFacts`, NatterAgent for
        // the `ScriptedHarness` the server launches, NatterApprovals for
        // `PermissionAsk`/`ApprovalEffect` — the server's own vocabulary is made of
        // all four (modules.json testExtra).
        .testTarget(
            name: "NatterServerTests",
            dependencies: [
                "NatterServer", "NatterProtocol", "NatterConversation", "NatterAgent",
                "NatterApprovals", "NatterTestSupport",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // NatterClient (PR 6.2): `ConversationViewModel.apply`'s H4 order against a
        // coalesced frame carrying assistant growth and a fresh partial, the
        // `drainLatest` rescue and its `seq` guard, `ViewStatePublisher`'s
        // emit-only-when-dirty and monotone `seq`, and `InProcessLink` round-tripping
        // every `ServerMessage`/`ClientMessage` sample through the codec. Since PR
        // 6.3 also `ClientProjection` (the fold, stable row identity, the revision
        // counters, the strict divergence report) and `ClientStatus`'s composition
        // table row by row. Since PR 7.1 also `EngineLifecycleCoordinator` — the
        // app's engine-lifecycle state machine, driven by a fake engine that parks
        // inside `stop()` for as long as a test likes; no new dependency, since the
        // machine is expressed against two local protocols. NatterProtocol
        // for the messages and the transport; NatterSupport for `ManualClock` and
        // `LockedBox`; NatterCues for the `RecordingCuePlayer` a `VoiceClient` is
        // built over (modules.json testExtra). NatterSpeech since natter#135, for the
        // `SpokenSentence` values `ReadAlongTests` queues (NatterClient imports it itself).
        .testTarget(
            name: "NatterClientTests",
            dependencies: [
                "NatterClient", "NatterProtocol", "NatterSupport", "NatterCues",
                "NatterTestSupport", "NatterSpeech",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Replay goldens (plan Phase 3.1): the endpointing / calibration /
        // dedup / continuation / gated-flush block's decisions, pinned to the
        // tick under a ManualClock before PRs 3.2/3.3/3.5 move the code. Holds
        // `TraceReplayer` (it needs `@testable` for PipelineBackends' internal
        // seam and the engine's `drain()`, which is why it is not in
        // NatterTestSupport) plus the scenario scripts and their goldens.
        // Every dependency is listed in modules.json testExtra.
        .testTarget(
            name: "NatterReplayTests",
            dependencies: [
                "NatterComposition", "NatterTestSupport", "NatterSupport", "NatterTrace",
                "NatterProtocol", "NatterAgent", "NatterApprovals", "NatterCues",
                // TraceReplayer.swift's imports, declared since 2026-09-24 (rule 7).
                "NatterAudio", "NatterSpeech",
            ],
            // Not resources: a golden is read (and, with NATTER_UPDATE_GOLDENS,
            // written) through `#filePath` in the source tree, so a copy in
            // .build would be the wrong file. Excluded so SwiftPM stops warning
            // about files it cannot classify.
            exclude: ["Goldens"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The composition layer's own tests, `NatterCharacterizationTests` until PR
        // 8.1 renamed the target with the module it is about (plan 8.1: "kept as
        // `NatterCompositionTests` importing `NatterComposition`"). What it holds is
        // what a characterization target was always for and still is the only place
        // to assert: a whole `VoiceSession` over null backends and a
        // `ScriptedHarness`, read through its recorder — the three approval channels
        // persisting a standing rule (5.2b), the spoken-answer authority rule (ADR
        // 0010 §3), a headless turn end to end, and `AppModel`'s half of the same.
        // `NatterApp` is still a dependency for the last of those, and remains
        // the one test target allowed to depend on an executable (modules.json
        // testExtra). `resources:` dropped in PR 5.1: narration-cases.json was the
        // only fixture this target had, and it moved to NatterApprovalsTests with
        // NarrationTests.swift. NatterPersistence since 2026-09-24, for the
        // `ChatStore` a test hands `AppModel` so it never opens the real chat list.
        // DiffViewKit since 2026-09-28, for the `FileDiff` values the Changes
        // window's git reader (`GitWorkspace`, in NatterApp) returns.
        // NatterDisplay since 2026-09-28 (ADR 0018, natter#202 phase B):
        // VoiceSessionDisplayChannelTests drives a real DisplayChannel
        // through VoiceSession with a DisplaySocketClient.
        // NatterCanvas since 2026-10-03 (natter#206 phase B): StubCanvasHost
        // stands in for a CanvasPanel in AppModelCanvasTests.
        // NatterStyle since 2026-10-10 (ADR 0022): StatusKindMappingTests pins which
        // look StatusCapsule picks for a ChatStatus and a waiting approval.
        .testTarget(
            name: "NatterCompositionTests",
            dependencies: [
                "NatterComposition", "NatterApp", "NatterTestSupport",
                "NatterAudio", "NatterSpeech", "NatterAgent", "NatterApprovals",
                "NatterClient", "NatterProtocol", "NatterTrace", "NatterSupport",
                "NatterPersistence", "DiffViewKit", "NatterDisplay", "NatterCanvas",
                "NatterStyle",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The CLI's own tests (natter#251, 2026-10-11): the pure parts of `natter
        // chat`'s terminal — what it prints of a streaming reply
        // (`ShownReplyStream`) and, with line mode, what a key does. They live in
        // the executable because nothing else uses them, and a test target may
        // depend on the target it is named for (check-architecture.py rule 4).
        // NatterSpeech for `ReplySay`, which the tests compare against; listed in
        // modules.json testExtra. Swift 6, though `natter` itself is still v5.
        .testTarget(
            name: "natterTests",
            dependencies: ["natter", "NatterSpeech"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
