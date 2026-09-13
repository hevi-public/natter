import Foundation
import NatterAgent
import NatterAudio
import NatterCues
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
@testable import SpeechChatCore

/// Runs a `ReplayScript` through a real `ChatEngine` and hands back the
/// decisions it made (plan §3 PR 3.1).
///
/// Everything outside the engine is a fake under the script's control: the
/// clock (`ManualClock`), the 0.25 s tick (`ManualTickSource`), the recognizer
/// (`ScriptedSpeechSource`), the agent (`ReplayHarness`), the audio graph and
/// its playback (`ScriptedAudioBackend`), synthesis (`ScriptedSynthesizer`),
/// the cue player (`RecordingCuePlayer`) and the flight recorder's sink
/// (`InMemorySink`). No device, no subprocess, no wall-clock waiting: a 70 s
/// thinking ladder costs milliseconds.
///
/// ## Determinism: three mechanisms, in order of preference
///
/// 1. **Synchronous injection.** Ticks, mic levels and every control gesture
///    reach the engine's event stream on the replayer's own thread
///    (`ManualTickSource.fire` → `yield`, the tap's `onLevel` → `yield`,
///    `sendText`/`micPress`/… → `yield`). Their order is the script's order,
///    by construction.
/// 2. **Uptake rendezvous.** The recognizer and the agent reach the engine
///    through detached forwarding pumps, so `emit` returning would otherwise
///    say nothing about when the event arrives. `UptakeChannel` makes `emit`
///    return only after the pump has forwarded it.
/// 3. **`ChatEngine.drain()`**, after every input: one sentinel event through
///    the same stream, awaited. When it returns, everything delivered before it
///    has been handled — so advancing the clock cannot race a pending decision.
///
/// The one effect none of those covers is `.spokenEnd`: the playback pump
/// yields it AFTER `ScriptedAudioBackend.play` returns, where no fake can
/// observe it. For that, and for `.spokenStart` (yielded just before `play`),
/// the replayer waits on the recorder line the engine writes when it HANDLES
/// the event — `play start` / `play end`. That wait spins on `Task.yield()`
/// before it ever sleeps, and a timeout is a test failure naming what it was
/// waiting for, never a silent pass.
final class TraceReplayer {
    /// Anything a script cannot be driven to do. Always a test failure: a
    /// replay that quietly skipped an input would pin the wrong behaviour.
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// How long to wait for an effect that travels through the engine's own
    /// pumps (synthesis → playback → `.spokenStart`). Generous: the normal path
    /// is well under a millisecond, and the only thing this bounds is a hang.
    private static let effectTimeout: TimeInterval = 10

    let clock: ManualClock
    let ticks = ManualTickSource()
    let sink = InMemorySink()
    let cues: RecordingCuePlayer
    let speech = ScriptedSpeechSource()
    let harness = ReplayHarness()
    let audio = ScriptedAudioBackend()
    let synthesizer = ScriptedSynthesizer()
    let engine: ChatEngine
    let config: ChatConfig
    private let origin: Date
    /// Working cues played by the time of the last `stopWorking()`, so the
    /// recording player can answer `.cut` vs `.none` the way a real player
    /// would (it is the only one that can see whether a sound was still
    /// going). Without it no `think cue cut` line ever appears in a golden.
    private let workingCuesAtLastStop = LockedBox(0)

    /// The approval narrator is the one piece of this path that is
    /// non-deterministic by nature — an on-device model, a 0.8 s wall-clock
    /// deadline, and an availability that depends on the machine. Its existing
    /// probe seam turns it off, so every replay gets the deterministic
    /// template announcement (the same choice `verify-narration.sh` makes for
    /// its template rows). Set once per process, before any engine is built.
    private static let narratorDisabled: Bool = {
        setenv("SPEECHCHAT_NO_NARRATOR", "1", 1)
        return true
    }()

    /// `auditoryCues` stays ON: the cue ladders are part of what the goldens
    /// pin, and `RecordingCuePlayer` makes no sound. Everything else is
    /// `ChatConfig`'s own default, so a scenario only states what it changes.
    static func defaultConfig() -> ChatConfig {
        var config = ChatConfig()
        config.ttsEngine = .apple        // never consulted; the synthesizer is a fake
        return config
    }

    init(config: ChatConfig = TraceReplayer.defaultConfig()) {
        precondition(Self.narratorDisabled)
        self.config = config
        let clock = ManualClock()
        self.clock = clock
        origin = clock.now
        let counter = workingCuesAtLastStop
        let playedBox = LockedBox<RecordingCuePlayer?>(nil)
        cues = RecordingCuePlayer(now: { clock.now }, stopWorkingOutcome: {
            let played = playedBox.get()?.played.filter {
                $0.cue == .turn(.working) || $0.cue == .turn(.workingLate)
            }.count ?? 0
            let before = counter.mutate { seen -> Int in
                let previous = seen
                seen = played
                return previous
            }
            return played > before ? .cut : .none
        })
        playedBox.set(cues)
        let speech = self.speech
        let harness = self.harness
        let audio = self.audio
        let synthesizer = self.synthesizer
        engine = ChatEngine(
            config: config,
            clock: clock,
            tickSource: ticks,
            backends: PipelineBackends(
                microphoneAuthorization: {},
                provisionsLocalVoices: false,
                speechSource: { _ in speech },
                audio: { audio },
                harness: { _ in harness },
                synthesizer: { _ in synthesizer }
            ),
            traceSinks: [sink],
            cues: cues
        )
    }

    // MARK: running a script

    /// Starts the engine, delivers every input at its stamp, stops the engine.
    @discardableResult
    func run(_ script: ReplayScript) async throws -> EngineFinalState {
        await engine.start()
        await engine.drain()
        guard await engine.status == .listening else {
            throw Failure(description: "engine did not reach .listening: \(await engine.status)")
        }
        for input in script.inputs {
            clock.set(origin.addingTimeInterval(input.t))
            try await deliver(input)
        }
        let final = await engine.stop()
        return final
    }

    private func deliver(_ input: ReplayInput) async throws {
        let releasesBefore = audio.releases.count
        let playEndsBefore = lineCount(prefix: "play end")
        switch input {
        case .tick:
            // Stamped with the engine's own clock: the consumer-lag watchdog
            // measures `now − produced`, and a produced-in-the-past tick would
            // fabricate a `tick consumer lag` line.
            ticks.fire(at: clock.now)
        case .sttPartial(_, let text):
            await speech.emit(text, isFinal: false)
        case .sttFinal(_, let text):
            await speech.emit(text, isFinal: true)
        case .micLevel(_, let level):
            audio.injectLevel(level)
        case .harness(_, let event):
            let permBefore = lineCount(prefix: "perm ")
            await harness.emit(event.event)
            if case .permissionAsk = event {
                // An ask's announcement is composed off the actor (the
                // narrator's bounded head start) and spoken from a child task,
                // so `perm ASK` is handled long before the announcement is
                // queued. Both outcomes write a second `perm ` line — `perm
                // narrate …` for an announced ask, `perm auto-allow …` for one
                // already always-allowed — so that is what to wait for.
                await engine.drain()
                try await waitForLines(
                    prefix: "perm ", atLeast: permBefore + 2,
                    context: "the ask's announcement (or auto-allow)")
            }
        case .playbackStarted:
            try await waitForPlaybackStart()
        case .playbackFinished:
            if !audio.isPlaying { try await waitForPlaybackStart() }
            audio.finishPlayback()
            // Belt and braces: `finishPlayback` on a backend that is not yet in
            // `play` arms a pending release instead, and then no `.spokenEnd` is
            // coming for this input. The wait above makes that impossible; this
            // says so out loud rather than leaving a silent skip.
            guard audio.releases.count > releasesBefore else {
                throw Failure(description: "playbackFinished released nothing — no sentence was playing")
            }
        case .userText(_, let text):
            engine.sendText(text)
        case .control(_, let action):
            apply(action)
        case .decision(_, let requestID, let decision):
            engine.decidePermission(requestID: requestID, decision)
        }
        await engine.drain()
        // A sentence released while this input was being handled means the
        // playback pump is about to yield `.spokenEnd` — from its own task,
        // after `play` returned, which is the one place no fake can rendezvous.
        // Wait for the engine to have HANDLED it (the recorder line proves it)
        // so the next input cannot overtake it.
        let released = audio.releases.count - releasesBefore
        if released > 0 {
            try await waitForLines(
                prefix: "play end", atLeast: playEndsBefore + released,
                context: "the playback pump's spokenEnd")
        }
    }

    private func apply(_ action: ReplayControl) {
        switch action {
        case .micPress: engine.micPress()
        case .micRelease: engine.micRelease()
        case .micToggle: engine.micToggle()
        case .forceSend: engine.sendNow()
        case .interrupt: engine.interrupt()
        case .setBargeIn(let mode): engine.setBargeIn(mode)
        }
    }

    /// Waits for the next sentence to be both announced and in flight: the
    /// engine has HANDLED its `.spokenStart` (the `play start` line proves it)
    /// AND the playback pump has reached `play`, where a release can land.
    ///
    /// Both halves are needed, and the second one cost a flake to learn:
    /// `.spokenStart` is yielded just BEFORE `play` is called, so the line can
    /// be in the trace while the backend is not yet parked — and a
    /// `finishPlayback` (or a barge-in's `stopPlayback`) arriving in that window
    /// has nothing to release.
    private func waitForPlaybackStart() async throws {
        try await waitForLines(
            prefix: "play start", atLeast: lineCount(prefix: "play start") + 1,
            context: "the playback pump reaching the next sentence")
        try await waitUntil(
            { [audio] in audio.isPlaying },
            context: "the playback pump entering play() for the sentence it just announced")
    }

    /// Spins until the recorder holds `count` lines with `prefix`.
    private func waitForLines(prefix: String, atLeast count: Int, context: String) async throws {
        try await waitUntil(
            { [self] in lineCount(prefix: prefix) >= count },
            context: "\(count) × \"\(prefix)\" (\(context))")
    }

    /// `Task.yield()` first and for a long while — what is being waited on is a
    /// runnable task on another executor, not a timer — then 1 ms sleeps as a
    /// liveness fallback, then a failure that says what never arrived. The
    /// result is deterministic: either the effect lands (and the `drain()` that
    /// follows orders everything behind it) or the test fails loudly.
    private func waitUntil(_ condition: () -> Bool, context: String) async throws {
        let deadline = Date().addingTimeInterval(Self.effectTimeout)
        var spins = 0
        while !condition() {
            if Date() > deadline {
                throw Failure(description: """
                    timed out after \(Self.effectTimeout)s waiting for \(context); \
                    the recorder holds:
                    \(recordedLines.joined(separator: "\n"))
                    """)
            }
            if spins < 200 {
                await Task.yield()
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
            spins += 1
        }
        await engine.drain()
    }

    // MARK: what the run produced

    /// Every prose line the recorder holds, in order.
    var recordedLines: [String] {
        sink.events.compactMap { event in
            guard case .raw(let line) = event.kind else { return nil }
            return line
        }
    }

    private func lineCount(prefix: String) -> Int {
        recordedLines.reduce(0) { $0 + ($1.hasPrefix(prefix) ? 1 : 0) }
    }

    /// The golden's content: the decisions, one per line, stamped.
    var decisions: String {
        DecisionTrace.render(from: sink.events)
    }

    var violations: [TraceInvariants.Violation] {
        TraceInvariants.check(sink.events)
    }
}
