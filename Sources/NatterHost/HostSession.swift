import Foundation
import NatterApprovals
import NatterClient
import NatterComposition
import NatterHostProtocol
import NatterProtocol

/// One `VoiceSession` for the life of the process, driven by `HostCommand`s
/// and reported as `HostMessage`s. The same composition `natter chat` runs
/// (`Sources/natter/Chat.swift`): real engine, real `claude`, the standing
/// "always allow" rules from the same store, with a frame writer where the
/// terminal renderer would be.
///
/// v0 of ADR 0015's host: one conversation, no conversation list. Hosting
/// `AppModel` instead is the later step that brings the list and settings.
@MainActor
final class HostSession {
    /// v0 builds exactly one engine, so this never changes. It is on every
    /// frame anyway: a frontend orders by `(engineGen, seq)` from day one, so
    /// the host that swaps engines changes nothing on the other side.
    nonisolated static let engineGen: UInt64 = 1

    private enum Input: Sendable {
        case command(HostCommand)
        case inputClosed
        case outputClosed
    }

    private let engine: VoiceSession
    private let config: ChatConfig
    private let channel: ProtocolChannel
    private let permissions: PermissionRuleStore

    init(options: HostOptions, channel: ProtocolChannel) {
        let permissions = PermissionRuleStore()
        var config = options.config
        config.alwaysAllowedTools = permissions.alwaysAllowed
        self.permissions = permissions
        self.config = config
        self.channel = channel
        self.engine = VoiceSession(
            config: config,
            backends: options.headless ? .headless : .live,
            onApprovalResolved: { resolved in
                // Every settled ask, whichever channel answered it — the same
                // recording `natter chat` and the app do (ADR 0010 §4).
                Task { @MainActor in
                    permissions.record(resolved.ask, decision: resolved.decision)
                }
            })
    }

    /// Serves commands until the frontend says `shutdown`, stops reading, or
    /// closes the command pipe; then stops the engine and exits the process.
    func run() async -> Never {
        let (inputs, feed) = AsyncStream<Input>.makeStream()
        let writer = FrameWriter(fd: channel.output, onClosed: { feed.yield(.outputClosed) })
        writer.start()
        writer.post(.hello(HostHello(hostPID: getpid())))

        // H9: the frontend has something to draw before any engine emits.
        let seed = VoiceSession.seedSnapshot(
            restoredTranscript: [], restoredPendingSpeech: nil, bargeIn: config.bargeIn)
        let micMode = config.micMode
        writer.post(view: Self.frame(seed, micMode: micMode), transcript: seed.transcript)

        let snapshots = engine.snapshots
        Task.detached {
            for await state in snapshots {
                writer.post(view: Self.frame(state, micMode: micMode), transcript: state.transcript)
            }
        }

        CommandReader.start(
            fd: channel.input,
            onLine: { line in
                do {
                    feed.yield(.command(try HostCodec.json.decodeCommand(Data(line))))
                } catch {
                    let text = String(decoding: line, as: UTF8.self)
                    FileHandle.standardError.write(Data("NatterHost: ignoring unreadable command \(text): \(error)\n".utf8))
                }
            },
            onEnd: { feed.yield(.inputClosed) })

        for await input in inputs {
            switch input {
            case .command(.shutdown): await shutdown(.shutdown, writer: writer)
            case .command(let command): await handle(command, writer: writer)
            case .inputClosed: await shutdown(.inputClosed, writer: writer)
            case .outputClosed: await shutdown(.outputClosed, writer: writer)
            }
        }
        await shutdown(.inputClosed, writer: writer)
    }

    /// In arrival order: the stream has one consumer, and every await here is
    /// the engine's own (`beginStart`/`stop` are await-free on its actor, G3).
    private func handle(_ command: HostCommand, writer: FrameWriter) async {
        switch command {
        case .start: await engine.beginStart()
        case .stop: _ = await engine.stop()
        case .sendText(let text): engine.sendText(text)
        case .sendNow: engine.sendNow()
        case .micPress: engine.micPress()
        case .micRelease: engine.micRelease()
        case .micToggle: engine.micToggle()
        case .interrupt: engine.interrupt()
        case .setBargeIn(let mode): engine.setBargeIn(mode)
        case .decide(let requestID, let decision):
            engine.decidePermission(requestID: requestID, decision)
        case .resync: writer.requestResync()
        case .shutdown: break  // run() routes it to shutdown(_:writer:)
        }
    }

    /// `stop()` refuses every parked ask before the harness goes
    /// (`INV-DENYALL-before-interrupt`), which is the whole point of stopping
    /// rather than just exiting: an orphaned host must never keep a live mic
    /// or an ask waiting on an answer nobody can give. Bounded at 3 s end to
    /// end, like the app's quit (`NatterApp.swift`, `applicationShouldTerminate`).
    private func shutdown(_ reason: HostExit.Reason, writer: FrameWriter) async -> Never {
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(0) }
        _ = await engine.stop()
        // Let the snapshot task hand the final frame to the writer first.
        try? await Task.sleep(for: .milliseconds(100))
        _ = writer.finish(HostExit(reason: reason), timeout: 1)
        exit(0)
    }

    nonisolated static func frame(_ state: ClientViewState, micMode: MicMode) -> ViewFrame {
        ViewFrame(
            engineGen: engineGen,
            seq: state.seq,
            emittedAt: state.emittedAt,
            status: state.status,
            partialText: state.partialText,
            micOpen: state.micOpen,
            micMode: micMode,
            bargeIn: state.bargeIn,
            activeModel: state.activeModel,
            claudeSessionID: state.claudeSessionID,
            approvals: state.pendingApprovals.map {
                ApprovalCard(requestID: $0.requestID, title: $0.friendlyName, summary: $0.inputSummary)
            },
            transcript: nil)
    }
}
