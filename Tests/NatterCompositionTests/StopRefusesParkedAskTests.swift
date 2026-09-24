import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
import NatterApprovals
@testable import NatterComposition
import NatterProtocol

/// `VoiceSession.stop()` with an ask still parked: the harness is told no before
/// it is shut down, and nothing is recorded as a decision (security checklist
/// Q5: "on a timeout, disconnect, or shutdown, is every parked ask refused —
/// never approved, never left dangling?").
///
/// The queue half is `ApprovalQueueTests.denyAllAtTeardownIsSilent`. This pins
/// the engine half, which is what `NatterHost` relies on when its command pipe
/// closes (ADR 0015): EOF → `stop()` → this.
///
/// The refusal is also in the trace. Until 2026-09-24 it was not:
/// `stopInternal()` closed the recorder before it called `denyPendingApprovals`,
/// so the `perm deny-all (engine stop)` line was produced and dropped (seen in a
/// real `NatterHost` run, reported in ADR 0015's PR, fixed by natter#181). The
/// second test pins the fix, and `scripts/verify-host.sh eof` checks the same
/// line in a live run.
struct StopRefusesParkedAskTests {
    private final class ResolutionLog: Sendable {
        private let state = Mutex<[NatterApprovals.ApprovalResolved]>([])
        func record(_ resolved: NatterApprovals.ApprovalResolved) { state.withLock { $0.append(resolved) } }
        var resolved: [NatterApprovals.ApprovalResolved] { state.withLock { $0 } }
    }

    private struct Parked {
        let engine: VoiceSession
        let harness: ScriptedHarness
        let sink: InMemorySink
        let log: ResolutionLog
    }

    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { if case .raw(let line) = $0.kind { return line } else { return nil } }
    }

    /// A running session with one Bash ask parked and nothing answering it.
    private func parkedSession() async -> Parked {
        let sink = InMemorySink()
        let log = ResolutionLog()
        let harness = ScriptedHarness { _, _ in [] }   // parks: the ask is emitted out of band
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in ScriptedSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false        // no NSSound in a test process
        let engine = VoiceSession(
            config: config, clock: ManualClock(), tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink],
            onApprovalResolved: { [log] resolved in log.record(resolved) }
        )
        await engine.start()
        engine.sendText("tidy the build folder")
        harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_parked", toolName: "Bash", displayName: "Bash",
            inputSummary: "rm -rf .build", rawArgument: "rm -rf .build"
        )))
        // The harness delivers on its own task, so the ask can land after a drain.
        let deadline = Date().addingTimeInterval(10)
        while !lines(sink).contains(where: { $0.hasPrefix("perm ASK Bash") }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        await engine.drain()
        #expect(lines(sink).contains { $0.hasPrefix("perm ASK Bash") }, "the ask must be parked before stop")
        #expect(harness.responses.isEmpty, "nothing may answer the ask before stop")
        return Parked(engine: engine, harness: harness, sink: sink, log: log)
    }

    @Test("stopping with an ask parked refuses it to the harness and records no decision", .tags(.security))
    func stopRefusesTheParkedAsk() async throws {
        let parked = await parkedSession()
        let harness = parked.harness

        _ = await parked.engine.stop()

        #expect(harness.responses.map(\.requestID) == ["req_parked"])
        #expect(harness.responses.map(\.allow) == [false])
        #expect(harness.responses.map(\.message) == ["The conversation ended before the user answered."])
        #expect(harness.shutdownCount == 1)
        // A refusal nobody gave is not a decision: the rule store's history must
        // not show one (`INV-S81-no-decision-without-input`).
        #expect(parked.log.resolved.isEmpty)
    }

    @Test("a stop that refuses a parked ask records the refusal in the trace, after engine.stop", .tags(.security))
    func stopRecordsTheRefusal() async throws {
        let parked = await parkedSession()
        let sink = parked.sink

        _ = await parked.engine.stop()

        #expect(lines(sink).filter { $0.hasPrefix("perm deny-all") } == ["perm deny-all (engine stop) n=1"])
        // `.engineStop` opens the teardown and the refusal is part of it, so the
        // line follows the marker; the stop marker itself is still recorded once.
        let kinds = sink.events.map { event -> String in
            if case .raw(let line) = event.kind { return line }
            return event.kind.name
        }
        #expect(kinds.filter { $0 == "engine.stop" }.count == 1)
        let stopAt = try #require(kinds.firstIndex(of: "engine.stop"))
        let denyAt = try #require(kinds.firstIndex(of: "perm deny-all (engine stop) n=1"))
        #expect(stopAt < denyAt)
        // Still closed by the stop — only later than before.
        #expect(sink.isClosed)
    }
}
