import Combine
import Foundation
import NatterAppModel
import NatterApprovals
import NatterClient
import NatterComposition
import NatterHostProtocol
import NatterProtocol

/// The SwiftUI app's `AppModel`, driven by `HostCommand`s and reported as
/// `HostMessage`s (ADR 0015, ADR 0016). The same model the app runs — the
/// conversation list, preferences, titling, the engine swap on select — with
/// a frame writer where the views would be, and no AppKit: the model's stem
/// and waker hooks are left at their no-ops.
///
/// State leaves in two messages. `view` is built from the selected
/// conversation's view model (the engine's MainActor mirror) and `sidebar`
/// from the model; both are rebuilt one main-queue turn after anything they
/// read announces a change, because `@Published` fires in `willSet`.
@MainActor
final class HostSession {
    private enum Input: Sendable {
        case command(HostCommand)
        case inputClosed
        case outputClosed
    }

    private let model: AppModel
    private let channel: ProtocolChannel
    private var writer: FrameWriter?

    /// Bumped whenever the model publishes a new view model, i.e. a new
    /// engine: `seq` restarts with each one, so frames order by the pair.
    private var engineGen: UInt64 = 0
    private var boundViewModel: ObjectIdentifier?
    private var subscriptions: [AnyCancellable] = []
    private var viewModelSubscription: AnyCancellable?
    private var flushScheduled = false
    /// What the frontend's sidebar last got at once, to tell a selection or
    /// membership change (sent immediately) from a title or time change
    /// (throttled by the writer).
    private var lastImmediateSidebar: (selected: UUID?, ids: [UUID])?

    init(options: HostOptions, channel: ProtocolChannel) {
        self.channel = channel
        let model = AppModel(config: options.base, backends: options.headless ? .headless : .live)
        if options.setsDeviceSettings {
            // Exactly the settings sheet's Apply: the device half lands in this
            // host's preferences (ADR 0011) and the stopped engine is rebuilt.
            model.apply(
                config: options.applyingDeviceSettings(to: model.effectiveConfig),
                defaultModel: model.preferences.defaultModel)
        }
        self.model = model
    }

    /// Serves commands until the frontend says `shutdown`, stops reading, or
    /// closes the command pipe; then shuts the model down and exits.
    func run() async -> Never {
        let (inputs, feed) = AsyncStream<Input>.makeStream()
        let writer = FrameWriter(fd: channel.output, onClosed: { feed.yield(.outputClosed) })
        self.writer = writer
        writer.start()
        writer.post(.hello(HostHello(hostPID: getpid())))

        subscriptions.append(model.objectWillChange.sink { [weak self] _ in self?.scheduleFlush() })
        // H9: the seeded view model already holds the restored transcript, so
        // the frontend has the conversation before any engine starts.
        flush()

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
            case .command(let command): handle(command, writer: writer)
            case .inputClosed: await shutdown(.inputClosed, writer: writer)
            case .outputClosed: await shutdown(.outputClosed, writer: writer)
            }
        }
        await shutdown(.inputClosed, writer: writer)
    }

    /// In arrival order, each synchronous: the model's lifecycle operations
    /// enqueue on its own FIFO chain, and the engine's control calls yield
    /// into its event stream.
    private func handle(_ command: HostCommand, writer: FrameWriter) {
        switch command {
        case .start: model.start()
        case .stop: model.stop()
        case .sendText(let text): model.engine?.sendText(text)
        case .sendNow: model.engine?.sendNow()
        case .micPress: model.engine?.micPress()
        case .micRelease: model.engine?.micRelease()
        case .micToggle: model.engine?.micToggle()
        case .interrupt: model.engine?.interrupt()
        case .setBargeIn(let mode): model.setBargeIn(mode)
        // The card's path (`AppModel.decide` calls the same thing). An id from
        // a card of an engine since swapped away is unknown to the new one,
        // which refuses it.
        case .decide(let requestID, let decision): model.engine?.decidePermission(requestID: requestID, decision)
        case .resync: writer.requestResync()
        case .newConversation: model.newConversation()
        case .select(let id): model.select(id)
        case .shutdown: break  // run() routes it to shutdown(_:writer:)
        }
    }

    // MARK: frames

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { @MainActor [weak self] in self?.flush() }
    }

    private func flush() {
        flushScheduled = false
        guard let writer else { return }
        rebindViewModelIfNeeded()
        postSidebar(writer)
        postView(writer)
    }

    private func rebindViewModelIfNeeded() {
        let current = model.viewModel.map(ObjectIdentifier.init)
        guard current != boundViewModel else { return }
        boundViewModel = current
        viewModelSubscription = model.viewModel?.objectWillChange.sink { [weak self] _ in self?.scheduleFlush() }
        if current != nil { engineGen &+= 1 }
    }

    /// While a swap is in flight the model has no view model; nothing is sent
    /// and the sidebar's selection tells the frontend which view is coming.
    private func postView(_ writer: FrameWriter) {
        guard let viewModel = model.viewModel else { return }
        let frame = ViewFrame(
            engineGen: engineGen,
            seq: viewModel.lastAppliedSeq,
            emittedAt: viewModel.lastAppliedEmittedAt,
            status: viewModel.status,
            partialText: viewModel.partialText,
            micOpen: viewModel.micOpen,
            micMode: model.effectiveConfig.micMode,
            bargeIn: viewModel.bargeIn,
            activeModel: viewModel.activeModel,
            claudeSessionID: viewModel.claudeSessionID,
            approvals: viewModel.pendingApprovals.map {
                ApprovalCard(requestID: $0.requestID, title: $0.friendlyName, summary: $0.inputSummary)
            },
            transcript: nil,
            conversationID: model.selectedConversationID)
        writer.post(view: frame, transcript: viewModel.transcript)
    }

    private func postSidebar(_ writer: FrameWriter) {
        let conversations = model.sortedConversations
        let sidebar = Sidebar(
            conversations: conversations.map {
                ConversationSummary(id: $0.id, title: $0.displayTitle, updatedAt: $0.updatedAt, titling: model.isTitling($0.id))
            },
            selectedID: model.selectedConversationID)
        let shape = (selected: sidebar.selectedID, ids: conversations.map(\.id).sorted { $0.uuidString < $1.uuidString })
        let immediately = lastImmediateSidebar.map { $0.selected != shape.selected || $0.ids != shape.ids } ?? true
        if immediately { lastImmediateSidebar = shape }
        writer.post(sidebar: sidebar, immediately: immediately)
    }

    // MARK: shutdown

    /// The app's quit, minus AppKit (`NatterApp.swift`'s AppDelegate): flush,
    /// stop the side machinery, race the model's shutdown — which stops the
    /// engine, refusing every parked ask — against 3 s, flush the settled
    /// state, exit. An orphaned host must never keep a live mic or an ask
    /// waiting on an answer nobody can give.
    private func shutdown(_ reason: HostExit.Reason, writer: FrameWriter) async -> Never {
        model.flushStoreNow()
        model.stopAncillary()
        let model = self.model
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            MainActor.assumeIsolated { model.flushStoreNow() }
            exit(0)
        }
        // Last resort if the main queue itself is wedged.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(0) }
        await model.shutdownForTermination()
        model.flushStoreNow()
        // Let the final frames reach the writer first.
        flush()
        _ = writer.finish(HostExit(reason: reason), timeout: 1)
        exit(0)
    }
}
