import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
@testable import NatterComposition

/// natter#165 through the whole `VoiceSession`: `AppModel.stop()` keeps the engine
/// and `start()` restarts that same engine, so the second `claude` launch must
/// resume the session the first one began — not the id the engine's `ChatConfig`
/// was built with, which for a chat begun this app run is nil.
struct VoiceSessionRestartResumeTests {
    /// Every harness launch's `resumeSessionID`, in order. Each launch gets a fresh
    /// `ScriptedHarness` whose first turn reports `session`, as the CLI's init event
    /// does; a relaunch that resumes reports the same id, as `--resume` does.
    private final class Launches: Sendable {
        private let ids = Mutex<[String?]>([])
        let session: String
        init(session: String) { self.session = session }
        var resumed: [String?] { ids.withLock { $0 } }

        var backends: PipelineBackends {
            PipelineBackends(
                microphoneAuthorization: {},
                provisionsLocalVoices: false,
                speechSource: { _ in NullSpeechSource() },
                audio: { NullAudioBackend() },
                harness: { [self] config in
                    ids.withLock { $0.append(config.resumeSessionID) }
                    let session = config.resumeSessionID ?? self.session
                    return ScriptedHarness { _, turn in
                        (turn == 0 ? [.ready(session: session, model: "scripted-model")] : [])
                            + [.delta("Done."), .blockDone, .turnDone(isError: false, message: nil)]
                    }
                },
                synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) })
        }
    }

    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { event in
            if case .raw(let line) = event.kind { return line }
            return nil
        }
    }

    /// The harness pump is a real detached task, so wall time is unavoidable; the
    /// normal path finishes in well under a second.
    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func engine(
        resumeSessionID: String?, launches: Launches, sink: InMemorySink
    ) -> VoiceSession {
        var config = ChatConfig()
        config.auditoryCues = false        // no NSSound in a test process
        config.resumeSessionID = resumeSessionID
        return VoiceSession(
            config: config, clock: ManualClock(), tickSource: ManualTickSource(),
            backends: launches.backends, traceSinks: [sink])
    }

    @Test("a new conversation's engine, stopped after a turn and started again, resumes the session that turn began")
    func restartResumesSessionBegunThisRun() async throws {
        let launches = Launches(session: "S1")
        let sink = InMemorySink()
        let engine = engine(resumeSessionID: nil, launches: launches, sink: sink)

        await engine.start()
        engine.sendText("hi")
        await waitUntil(10) { lines(sink).contains { $0.hasPrefix("clde turnDone err=false") } }
        await engine.drain()
        let first = await engine.stop()
        #expect(first.claudeSessionID == "S1", "the scripted turn must have reported its session")

        await engine.start()
        #expect(await engine.status == .listening)
        #expect(launches.resumed == [nil, "S1"])
        _ = await engine.stop()
    }

    @Test("a configured resume id is what the engine's first launch resumes, and a restart before any reply keeps it")
    func configuredResumeIDSeedsFirstLaunch() async throws {
        let launches = Launches(session: "unused")
        let sink = InMemorySink()
        let engine = engine(resumeSessionID: "R0", launches: launches, sink: sink)

        await engine.start()
        #expect(launches.resumed == ["R0"])
        // No send, so the harness never reported an id: the seed is still the only
        // session this conversation is known to have.
        _ = await engine.stop()
        await engine.start()
        #expect(launches.resumed == ["R0", "R0"])
        _ = await engine.stop()
    }
}
