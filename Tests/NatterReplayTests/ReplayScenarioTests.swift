import Foundation
import NatterAgent
import NatterCues
import NatterProtocol
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// Hand-written replay scenarios, each pinned by a golden decision trace.
///
/// These are the regression net for PRs 3.2 (`NatterUtterance`), 3.3
/// (`NatterVoiceGate`) and 3.5 (`MicGatePolicy`): every endpoint hold, every
/// `SEND`, every cue in the ladder, stamped to the tick under a `ManualClock`.
/// A move that preserves behaviour changes no golden; one that changes a golden
/// is a behaviour change and is argued for in the PR body with an ADR or issue
/// (CONVENTIONS.md §6).
///
/// Each test also runs `TraceInvariants` over the whole recorded session, so a
/// scenario cannot pin a trace that breaks a rule which holds for every session.
struct ReplayScenarioTests {
    /// One scenario: run it, check the invariants, compare the golden.
    private func replay(
        _ script: ReplayScript,
        config: ChatConfig = TraceReplayer.defaultConfig(),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> TraceReplayer {
        let replayer = TraceReplayer(config: config)
        try await replayer.run(script)
        #expect(
            replayer.violations.isEmpty,
            Comment(rawValue: "trace invariants: "
                + replayer.violations.map(\.description).joined(separator: "\n")),
            sourceLocation: sourceLocation)
        // The client's view of the conversation is built from the wire since PR 6.3,
        // and the engine compares it with the server's own transcript on every
        // published frame (DEBUG). A divergence is report-only in the product, so it
        // would not fail a run on its own — and `app *` lines are deliberately not in
        // a golden's vocabulary. Every scenario therefore asserts it here: these are
        // the sessions with barge-ins, continuations, gated flushes and parked asks in
        // them, which is exactly where the two copies could drift.
        #expect(
            replayer.recordedLines.filter { $0.hasPrefix("app projection mismatch") }.isEmpty,
            Comment(rawValue: "wire/server transcript divergence: "
                + replayer.recordedLines.filter { $0.hasPrefix("app projection mismatch") }
                    .joined(separator: "\n")),
            sourceLocation: sourceLocation)
        try Goldens.expect(replayer.decisions, named: script.name, sourceLocation: sourceLocation)
        return replayer
    }

    private static func pushToTalk() -> ChatConfig {
        var config = TraceReplayer.defaultConfig()
        config.micMode = .pushToTalk
        return config
    }

    // MARK: the simplest thing that sends

    @Test("a typed turn: SEND, the reply spoken, the turn closed")
    func typedTurn() async throws {
        let script = ReplayScript.withTickGrid(
            name: "typed-turn", from: 0, to: 4,
            inputs: [
                .userText(t: 1.0, text: "what time is it"),
                .harness(1.1, .ready(session: "replay-session", model: "replay-model")),
                .harness(1.3, .delta("It is half past four.")),
                .harness(1.4, .blockDone),
                .playbackStarted(t: 1.5),
                .harness(1.6, .turnDone(isError: false, message: nil)),
                .playbackFinished(t: 2.4),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["what time is it"])
        #expect(replayer.synthesizer.generated.map(\.text) == ["It is half past four."])
    }

    // MARK: the endpoint arbiter

    @Test("an open-mic utterance endpoints after the pause and sends once")
    func openMicEndpoints() async throws {
        let script = ReplayScript.withTickGrid(
            name: "open-mic-endpoint", from: 0, to: 6,
            inputs: [
                .sttPartial(t: 1.0, text: "All"),
                .sttPartial(t: 1.2, text: "All right"),
                .sttPartial(t: 1.6, text: "All right testing"),
                .sttPartial(t: 2.0, text: "All right testing, testing"),
                .sttFinal(t: 2.4, text: "All right, testing, testing."),
                .harness(4.2, .ready(session: "replay-session", model: nil)),
                .harness(4.4, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["All right, testing, testing."])
    }

    @Test("mic levels calibrate the voice threshold, and both signals gate the send")
    func calibratedEndpoint() async throws {
        // 60 speech samples are needed before the threshold is derived, and
        // they are backfilled from the level ring only while volatile text is
        // GROWING (the recognizer lags the audio by about a second). So: a
        // level every 40 ms under a partial every 0.4 s, loud enough to be
        // distinguishable from the floor.
        var inputs: [ReplayInput] = []
        let words = ["Could", "Could you", "Could you read", "Could you read the",
                     "Could you read the file", "Could you read the file for",
                     "Could you read the file for me", "Could you read the file for me now"]
        for (index, text) in words.enumerated() {
            let at = 1.0 + Double(index) * 0.4
            for sample in 0..<10 {
                inputs.append(.micLevel(t: at - 0.4 + Double(sample) * 0.04, level: 0.02))
            }
            inputs.append(.sttPartial(t: at, text: text))
        }
        inputs.append(.sttFinal(t: 4.6, text: "Could you read the file for me now?"))
        let script = ReplayScript.withTickGrid(
            name: "calibrated-endpoint", from: 0, to: 8, inputs: inputs)
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["Could you read the file for me now?"])
        #expect(replayer.audio.levelsDeliveredCount == 80)
    }

    // MARK: continuation repair

    @Test("speech resumed before any reply is heard merges into one SEND")
    func continuationMergesTheUtterance() async throws {
        let script = ReplayScript.withTickGrid(
            name: "continuation", from: 0, to: 9,
            inputs: [
                .sttFinal(t: 1.0, text: "Open the file"),
                .harness(1.2, .ready(session: "replay-session", model: nil)),
                // … endpoints at ~2.5 and sends, then the user keeps going
                // inside newThoughtSeconds and nothing has been heard yet.
                .sttPartial(t: 3.0, text: "in the project"),
                .sttFinal(t: 3.4, text: "in the project folder."),
                .harness(4.0, .turnDone(isError: true, message: "(turn aborted)")),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["Open the file", "Open the file in the project folder."])
        #expect(replayer.harness.interruptCount == 1)
    }

    // MARK: barge-in

    @Test("speech over a playing reply barges in and cancels the sentence")
    func speechBargeIn() async throws {
        let script = ReplayScript.withTickGrid(
            name: "speech-barge-in", from: 0, to: 12,
            inputs: [
                .userText(t: 1.0, text: "tell me about the build"),
                .harness(1.1, .ready(session: "replay-session", model: nil)),
                .harness(1.2, .delta("The build has four targets.")),
                .harness(1.3, .blockDone),
                .playbackStarted(t: 1.4),
                .playbackFinished(t: 3.0),          // one sentence heard in full
                .harness(3.1, .delta("The first one is the core library.")),
                .harness(3.2, .blockDone),
                .playbackStarted(t: 3.4),
                // Past newThoughtSeconds and with a sentence already heard, so
                // this is an interruption and not a continuation.
                .sttFinal(t: 6.0, text: "stop, that is not what I asked"),
                .harness(6.4, .turnDone(isError: true, message: "(turn aborted)")),
            ])
        let replayer = try await replay(script)
        #expect(replayer.audio.releases == [.finished, .cancelled])
        #expect(replayer.harness.interruptCount == 1)

        // natter#191: the same two sentences as the pipeline timed them, recorded
        // through the whole hook → event → recorder path. Durations are not pinned
        // here: the scripted synthesizer and player park on the script, so they
        // measure the replayer's scheduling (SpeechPipelineTimingTests pins them).
        var synthesized: [String] = []
        var played: [String] = []
        for event in replayer.sink.events {
            switch event.kind {
            case .ttsSynth(let sentence, let type, _, let characters, let words, _, let outcome):
                synthesized.append("#\(sentence) \(type) \(outcome) chars=\(characters) words=\(words)")
            case .ttsPlay(let sentence, let type, let audioSeconds, _, let cancelled):
                played.append("#\(sentence) \(type) audio>0=\(audioSeconds > 0) cancelled=\(cancelled)")
            default:
                break
            }
        }
        #expect(synthesized == [
            "#1 reply rendered chars=27 words=5",
            "#2 reply rendered chars=34 words=7",
        ])
        #expect(played == [
            "#1 reply audio>0=true cancelled=false",
            "#2 reply audio>0=true cancelled=true",
        ])
    }

    @Test("a hanging volatile is promoted through the dedup gate at the endpoint")
    func volatilePromotedAtEndpoint() async throws {
        // The recognizer stops producing without ever finalizing — its output
        // can simply stop mid-utterance (field trace). The endpoint promotes
        // what is on the preview line rather than losing it.
        let script = ReplayScript.withTickGrid(
            name: "promote-volatile", from: 0, to: 6,
            inputs: [
                .sttPartial(t: 1.0, text: "have a look"),
                .sttPartial(t: 1.4, text: "have a look at the gate"),
                .harness(3.4, .ready(session: "replay-session", model: nil)),
                .harness(3.6, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["have a look at the gate"])
    }

    @Test("the space bar sends what is accumulated, volatile included")
    func forceSendTakesTheVolatile() async throws {
        let script = ReplayScript.withTickGrid(
            name: "force-send", from: 0, to: 4,
            inputs: [
                .sttFinal(t: 1.0, text: "Stop the build."),
                .sttPartial(t: 1.4, text: "and clean"),
                .control(t: 1.6, action: .forceSend),
                .harness(1.8, .ready(session: "replay-session", model: nil)),
                .harness(2.0, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["Stop the build. and clean"])
    }

    @Test("a backchannel while the reply plays is ignored, not sent")
    func backchannelIgnored() async throws {
        let script = ReplayScript.withTickGrid(
            name: "backchannel-ignored", from: 0, to: 8,
            inputs: [
                .userText(t: 1.0, text: "explain the tick loop"),
                .harness(1.1, .ready(session: "replay-session", model: nil)),
                .harness(1.2, .delta("The tick is the engine's spine.")),
                .harness(1.3, .blockDone),
                .playbackStarted(t: 1.4),
                .sttFinal(t: 2.0, text: "Mm-hmm."),
                .playbackFinished(t: 3.0),
                .harness(3.2, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.sent == ["explain the tick loop"])
        #expect(replayer.audio.releases == [.finished])
    }

    // MARK: the gated close-flush, all four reasons
    //
    // `flushGatedSend`'s four reasons are the whole of push-to-talk's "when is
    // the user actually finished" judgement, and each replaced a piece of the
    // audited fire-and-forget 600 ms fuse. One script each, so a golden names
    // the reason it pins.

    @Test("a push-to-talk release with the recognizer already settled flushes, and its tail duplicate is dropped")
    func gatedPreSettledAndTailDuplicate() async throws {
        let script = ReplayScript.withTickGrid(
            name: "gated-pre-settled-tail-duplicate", from: 0, to: 6,
            inputs: [
                .control(t: 1.0, action: .micPress),
                .sttPartial(t: 1.4, text: "can you check"),
                .sttFinal(t: 2.0, text: "Can you check the build log"),
                .control(t: 2.4, action: .micRelease),
                // The recognizer re-delivers audio the send already covered,
                // seconds late. It must not barge into the reply as if it were
                // freshly spoken, and it must not strand.
                .sttFinal(t: 3.6, text: "check the build log"),
                .harness(4.0, .ready(session: "replay-session", model: nil)),
                .harness(4.2, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script, config: Self.pushToTalk())
        #expect(replayer.harness.sent == ["Can you check the build log"])
    }

    @Test("a final arriving after the close flushes once its tail has settled")
    func gatedTailSettled() async throws {
        let script = ReplayScript.withTickGrid(
            name: "gated-tail-settled", from: 0, to: 5,
            inputs: [
                .control(t: 1.0, action: .micPress),
                .sttPartial(t: 1.4, text: "let's look at"),
                .control(t: 1.8, action: .micRelease),
                .sttFinal(t: 2.2, text: "Let's look at the logs."),
                .harness(3.2, .ready(session: "replay-session", model: nil)),
                .harness(3.4, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script, config: Self.pushToTalk())
        #expect(replayer.harness.sent == ["Let's look at the logs."])
    }

    @Test("a recognizer that goes quiet without finalizing does not hold the send hostage")
    func gatedRecognizerQuiet() async throws {
        let script = ReplayScript.withTickGrid(
            name: "gated-recognizer-quiet", from: 0, to: 5,
            inputs: [
                .control(t: 1.0, action: .micPress),
                .sttPartial(t: 1.2, text: "the build is"),
                .control(t: 1.6, action: .micRelease),
                .harness(3.4, .ready(session: "replay-session", model: nil)),
                .harness(3.6, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script, config: Self.pushToTalk())
        #expect(replayer.harness.sent == ["the build is"])
    }

    @Test("a recognizer that keeps talking without finalizing is flushed at the ceiling")
    func gatedCeiling() async throws {
        // Volatiles keep arriving inside the 1.5 s quiet window, so neither the
        // settled nor the quiet reason can fire: only the hard ceiling ends it.
        var inputs: [ReplayInput] = [
            .control(t: 1.0, action: .micPress),
            .control(t: 1.6, action: .micRelease),
        ]
        let words = ["the", "the gate", "the gate is", "the gate is still",
                     "the gate is still open", "the gate is still open here"]
        for (index, text) in words.enumerated() {
            inputs.append(.sttPartial(t: 1.2 + Double(index) * 1.0, text: text))
        }
        inputs.append(.harness(7.5, .ready(session: "replay-session", model: nil)))
        inputs.append(.harness(7.7, .turnDone(isError: false, message: nil)))
        let script = ReplayScript.withTickGrid(
            name: "gated-ceiling", from: 0, to: 8, inputs: inputs)
        let replayer = try await replay(script, config: Self.pushToTalk())
        #expect(replayer.harness.sent == ["the gate is still open here"])
    }

    // MARK: the approval path

    @Test("an ask holds with cues until it is answered, by voice-typed yes and by the card")
    func approvalHoldThenAnswer() async throws {
        let first = ReplayPermissionAsk(
            requestID: "ask-0001", toolName: "Bash", displayName: "Bash",
            inputSummary: "swift test", rawArgument: "swift test")
        let second = ReplayPermissionAsk(
            requestID: "ask-0002", toolName: "Write", displayName: "Write",
            inputSummary: "Sources/Thing.swift", rawArgument: "Sources/Thing.swift")
        let script = ReplayScript.withTickGrid(
            name: "approval-hold-and-answer", from: 0, to: 18,
            inputs: [
                .userText(t: 1.0, text: "run the tests"),
                .harness(1.1, .ready(session: "replay-session", model: nil)),
                .harness(1.5, .permissionAsk(first.ask)),
                .playbackStarted(t: 1.8),            // "… allow it?"
                .playbackFinished(t: 2.6),
                // The hold cue's lead-in is measured from the END of the
                // question, so the first ping lands at 4.1 and then every 2.5 s.
                .userText(t: 9.0, text: "yes"),
                .harness(10.0, .permissionAsk(second.ask)),
                .playbackStarted(t: 10.4),
                .playbackFinished(t: 11.2),
                .decision(t: 14.0, requestID: "ask-0002", decision: .deny),
                .harness(14.4, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        #expect(replayer.harness.responses.map(\.allow) == [true, false])
        #expect(replayer.harness.responses.map(\.requestID) == ["ask-0001", "ask-0002"])
        // Both announcements went through the same TTS pipeline as a reply.
        #expect(replayer.synthesizer.generated.count == 2)
    }

    // MARK: the thinking ladder

    @Test("a long silent turn walks the whole thinking ladder and escalates once")
    func thinkingLadder() async throws {
        // 70 s of a turn that runs tools and says nothing — the state natter#54
        // is about, and the one `verify-thinking.sh` needed a compressed clock
        // and a live agent to approximate. Here it is exact and free.
        let script = ReplayScript.withTickGrid(
            name: "thinking-ladder", from: 0, to: 72,
            inputs: [
                .userText(t: 1.0, text: "rewrite the gate"),
                .harness(1.1, .ready(session: "replay-session", model: nil)),
                .harness(20.0, .toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false)),
                .harness(40.0, .toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false)),
                .harness(70.0, .turnDone(isError: false, message: nil)),
            ])
        let replayer = try await replay(script)
        let working = replayer.cues.played.filter { $0.cue == .turn(.working) }
        let late = replayer.cues.played.filter { $0.cue == .turn(.workingLate) }
        #expect(late.count == 1, "the escalation sounds exactly once")
        #expect(working.count >= 7, "the ladder pings through the wait: \(working.count)")
    }
}
