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
/// closes (ADR 0015): EOF → `stop()` → this. It is asserted here rather than in
/// `scripts/verify-host.sh` because the refusal never reaches a trace —
/// `stopInternal()` closes the recorder before it calls `denyPendingApprovals`,
/// so the `perm deny-all (engine stop)` line is produced and dropped (verified
/// 2026-09-24 against a real run; reported, not changed, in ADR 0015's PR).
struct StopRefusesParkedAskTests {
    private final class ResolutionLog: Sendable {
        private let state = Mutex<[NatterApprovals.ApprovalResolved]>([])
        func record(_ resolved: NatterApprovals.ApprovalResolved) { state.withLock { $0.append(resolved) } }
        var resolved: [NatterApprovals.ApprovalResolved] { state.withLock { $0 } }
    }

    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { if case .raw(let line) = $0.kind { return line } else { return nil } }
    }

    @Test("stopping with an ask parked refuses it to the harness and records no decision", .tags(.security))
    func stopRefusesTheParkedAsk() async throws {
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

        _ = await engine.stop()

        #expect(harness.responses.map(\.requestID) == ["req_parked"])
        #expect(harness.responses.map(\.allow) == [false])
        #expect(harness.responses.map(\.message) == ["The conversation ended before the user answered."])
        #expect(harness.shutdownCount == 1)
        // A refusal nobody gave is not a decision: the rule store's history must
        // not show one (`INV-S81-no-decision-without-input`).
        #expect(log.resolved.isEmpty)
    }
}
