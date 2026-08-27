import AppKit
import SwiftUI
import SpeechChatCore
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    /// Observed render state. The engine itself is held un-observed below,
    /// only for its (synchronous, nonisolated-after-step-2) control calls.
    @ObservedObject var viewModel: EngineViewModel
    let engine: ChatEngine

    @State private var draftText = ""
    @State private var showingSettings = false
    @State private var showingFolderPicker = false
    @State private var isPinnedToBottom = true
    @State private var keyMonitor: Any?
    @State private var talkButtonPressed = false
    @FocusState private var draftFieldFocused: Bool

    private var micMode: MicMode { model.effectiveConfig.micMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            transcriptScrollView

            // Pinned, not inline in the transcript: the claude turn is PARKED
            // on this answer, so the prompt must not be scrollable away — and
            // it has to still be obvious to someone who walked off and came
            // back. The transcript records the outcome as a notice turn.
            if let ask = viewModel.pendingApprovals.first {
                approvalCard(ask, queued: viewModel.pendingApprovals.count - 1)
                    .padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Always-present slot: appearing/disappearing text must not resize
            // the transcript above it (that visibly swallowed the bottom of
            // the last reply and made the line flicker in and out).
            Text(viewModel.partialText.isEmpty ? " " : viewModel.partialText)
                .font(.callout)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.top, 6)
                .opacity(viewModel.partialText.isEmpty ? 0 : 1)

            statusRow
                .padding(.top, 8)

            Divider()
                .padding(.vertical, 10)

            controlsRow
        }
        .padding()
        // Drives the approval card's insert/remove transition. Keyed on the
        // ids, not the array, so a re-published equal list animates nothing.
        .animation(.snappy(duration: 0.25), value: viewModel.pendingApprovals.map(\.id))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(
                config: model.effectiveConfig,
                defaultModel: model.preferences.defaultModel,
                activeModel: viewModel.activeModel,
                permissions: model.permissions,
                onRevoke: { model.revokeAlwaysAllow($0) }
            ) { newConfig, newDefaultModel in
                model.apply(config: newConfig, defaultModel: newDefaultModel)
            }
        }
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
    }

    // MARK: - Push-to-talk key handling

    /// Space drives the mic in push-to-talk (hold) and toggle (press) modes.
    /// A local NSEvent monitor is the only way to see key-UP for the hold
    /// gesture — SwiftUI keyboard shortcuts fire on key-down only.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .applicationDefined]) { event in
            // Waker delivery proof: count our own synthetic events as they
            // arrive through the loop (see EventLoopWaker).
            if event.type == .applicationDefined {
                if event.subtype.rawValue == EventLoopWaker.wakerEventSubtype {
                    model.noteWakerReceived()
                    // RESCUE: apply the engine's newest snapshot synchronously
                    // from event dispatch. Queued MainActor jobs (the VM pump)
                    // starve during freezes, but this closure demonstrably
                    // runs 4x/s through them (round-11 v3 delivery counts) —
                    // so the transcript mirror advances even while the pump
                    // is parked. Resolved via the model, not the captured
                    // viewModel: the closure outlives engine swaps.
                    model.viewModel?.drainLatest()
                    // Display-update kick — the actual medicine. Field data:
                    // the pump delivered every probe THROUGH a 17s MainActor
                    // freeze, and WindowServer-routed input events didn't
                    // help either — but a real button press always did. The
                    // press's distinguishing consequence is a UI hit that
                    // dirties the display and forces an update cycle, which
                    // is what drains MainActor work on this macOS. So
                    // synthesize the consequence, not the cause: dirty one
                    // view per probe (4×/s) and let the update cycle run.
                    (NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first)?
                        .contentView?.needsDisplay = true
                    return nil  // consumed; nothing else wants these
                }
                return event
            }
            return handleSpaceKey(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returning nil consumes the event; everything unhandled passes through.
    /// The message field owning focus must not disable the talk key — the
    /// field holds focus more or less permanently once clicked (field bug):
    /// Space drives the mic whenever the draft is EMPTY, and only types once
    /// a message has actually been started (no message begins with a space).
    ///
    /// IMPORTANT: this closure outlives engine swaps (changing the mic mode
    /// rebuilds the engine), so the live engine must be resolved through the
    /// model at event time — the view's own `engine` property here would be
    /// the instance captured when the monitor was installed, already stopped
    /// after the first mode change (field bug: Space went completely dead).
    private func handleSpaceKey(_ event: NSEvent) -> NSEvent? {
        guard let liveEngine = model.engine, let liveVM = model.viewModel else { return event }
        // Status from the MainActor mirror: this NSEvent-monitor closure must
        // return synchronously and cannot await the actor. The mirror can lag
        // around start/stop boundaries; worst case a Space press yields into a
        // stopped engine's cleared continuation — a documented no-op.
        let running: Bool
        switch liveVM.status {
        case .idle, .failed: running = false
        default: running = true
        }
        guard micMode != .open, running,
              !draftFieldFocused || draftText.isEmpty,
              event.keyCode == 49 /* space */,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return event }
        switch event.type {
        case .keyDown:
            guard !event.isARepeat else { return nil }
            if micMode == .pushToTalk {
                liveEngine.micPress()
            } else {
                liveEngine.micToggle()
            }
        case .keyUp:
            if micMode == .pushToTalk { liveEngine.micRelease() }
        default:
            break
        }
        return nil
    }

    // MARK: - Transcript

    private var transcriptScrollView: some View {
        GeometryReader { outer in
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(viewModel.transcript) { turn in
                            turnRow(turn, maxBubbleWidth: outer.size.width * 0.65)
                                .id(turn.id)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                ))
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                // Animate only structural changes (turns added/removed), not
                // every streamed text delta — keying on the full transcript
                // restarted a 0.25s layout animation on each delta while a
                // reply streamed, which is visible jank.
                .animation(.snappy(duration: 0.25), value: viewModel.transcript.map(\.id))
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { oldGeometry, newGeometry in
                    // Content growth (a streaming reply, a new bubble) moves
                    // the bottom away from the viewport before the pin-scroll
                    // catches up — if that height change were allowed to
                    // unpin, the auto-follow would stop after the first
                    // delta. Only user scrolling (height unchanged) may
                    // change the pin.
                    guard oldGeometry.contentSize.height == newGeometry.contentSize.height else { return }
                    isPinnedToBottom = newGeometry.contentOffset.y
                        >= newGeometry.contentSize.height - newGeometry.containerSize.height - 60
                }
                .onChange(of: viewModel.transcript) { oldValue, newValue in
                    // Render-leg confirmation: this closure runs inside a
                    // SwiftUI update transaction, so reaching it proves the
                    // view graph consumed the applied transcript. BEFORE the
                    // guard — the proof must stand even when unpinned.
                    viewModel.noteRenderPass()
                    guard let last = newValue.last, isPinnedToBottom else { return }
                    if oldValue.map(\.id) != newValue.map(\.id) {
                        // A turn was added/removed: animate the scroll to it.
                        withAnimation(.easeOut(duration: 0.2)) {
                            scrollProxy.scrollTo(last.id, anchor: .bottom)
                        }
                    } else {
                        // Streaming delta in an existing turn: keep pinned to
                        // the bottom, but without spinning up (and repeatedly
                        // restarting) a scroll animation per delta.
                        scrollProxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
                .onAppear {
                    guard let last = viewModel.transcript.last else { return }
                    scrollProxy.scrollTo(last.id, anchor: .bottom)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isPinnedToBottom && !viewModel.transcript.isEmpty {
                        jumpToBottomButton(scrollProxy: scrollProxy)
                            .padding(10)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
            }
        }
    }

    private func jumpToBottomButton(scrollProxy: ScrollViewProxy) -> some View {
        Button {
            guard let last = viewModel.transcript.last else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                scrollProxy.scrollTo(last.id, anchor: .bottom)
            }
            isPinnedToBottom = true
        } label: {
            Image(systemName: "arrow.down")
                .font(.callout.weight(.semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    @ViewBuilder
    private func turnRow(_ turn: ChatTurn, maxBubbleWidth: CGFloat) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                bubble(turn.text, style: .user)
                    .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
            }
        case .assistant:
            HStack {
                bubble(turn.text, style: .assistant)
                    .frame(maxWidth: maxBubbleWidth, alignment: .leading)
                Spacer(minLength: 32)
            }
        case .notice:
            HStack {
                Spacer()
                noticeLabel(turn.text)
                Spacer()
            }
        }
    }

    // MARK: - Tool-permission approval

    private func approvalCard(_ ask: PermissionAsk, queued: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lock.badge.clock")
                    .foregroundStyle(.orange)
                Text("\(ask.friendlyName) needs your approval")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if queued > 0 {
                    Text("+\(queued) more")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(ask.inputSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Allow once") { model.decide(ask, .allowOnce) }
                    .buttonStyle(.glassProminent)
                Button("Always allow") { model.decide(ask, .allowAlways) }
                    .buttonStyle(.glass)
                Button("Deny") { model.decide(ask, .deny) }
                    .buttonStyle(.glass)
                    .tint(.red)
                Spacer()
                Text("or say “yes” / “no”")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(
            .regular.tint(.orange.opacity(0.22)),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private enum BubbleStyle { case user, assistant }

    private func bubble(_ text: String, style: BubbleStyle) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(style == .user ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                switch style {
                case .user:
                    shape.fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                case .assistant:
                    shape.fill(.regularMaterial)
                }
            }
            .textSelection(.enabled)
    }

    private func noticeLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
    }

    // MARK: - Status

    private var statusRow: some View {
        HStack {
            statusCapsule
            Spacer()
        }
    }

    private var statusCapsule: some View {
        HStack(spacing: 6) {
            statusIcon
            Text(statusLabel)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(statusForeground)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(statusGlass, in: Capsule())
    }

    @ViewBuilder
    private var statusIcon: some View {
        if awaitingApproval, !isFailed {
            Image(systemName: "lock.badge.clock")
                .symbolEffect(.pulse, options: .repeating)
        } else {
            pipelineStatusIcon
        }
    }

    @ViewBuilder
    private var pipelineStatusIcon: some View {
        switch viewModel.status {
        case .idle:
            Image(systemName: "moon.zzz")
        case .starting, .thinking:
            ProgressView()
                .controlSize(.small)
        case .listening:
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, options: .repeating)
        case .speaking:
            Image(systemName: "waveform.circle.fill")
                .symbolEffect(.pulse, options: .repeating)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
        }
    }

    private var awaitingApproval: Bool { !viewModel.pendingApprovals.isEmpty }

    private var statusForeground: Color {
        switch viewModel.status {
        case .failed: return .red
        default: return awaitingApproval ? .primary : .secondary
        }
    }

    private var statusGlass: Glass {
        if awaitingApproval, !isFailed { return .regular.tint(.orange.opacity(0.35)) }
        switch viewModel.status {
        case .failed: return .regular.tint(.red.opacity(0.35))
        case .listening: return .regular.tint(.green.opacity(0.25))
        case .speaking: return .regular.tint(.blue.opacity(0.25))
        default: return .regular
        }
    }

    private var isFailed: Bool {
        if case .failed = viewModel.status { return true }
        return false
    }

    private var statusLabel: String {
        // The claude turn is parked on the answer — say so instead of
        // "Thinking…", which reads as "nothing is needed from you".
        if awaitingApproval, !isFailed {
            let count = viewModel.pendingApprovals.count
            return count > 1 ? "Waiting for your approval (\(count))" : "Waiting for your approval"
        }
        switch viewModel.status {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .listening:
            guard micMode == .open || viewModel.micOpen else {
                return micMode == .pushToTalk
                    ? "Mic off — hold Space to talk"
                    : "Mic muted — press Space or the stem to talk"
            }
            return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    // MARK: - Controls

    private var isRunning: Bool {
        switch viewModel.status {
        case .idle, .failed: return false
        default: return true
        }
    }

    private var canInterrupt: Bool {
        switch viewModel.status {
        case .thinking, .speaking: return true
        default: return false
        }
    }

    private var controlsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        if isRunning {
                            model.stop()
                        } else {
                            model.start()
                        }
                    } label: {
                        Label(isRunning ? "Stop" : "Start", systemImage: isRunning ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.glass)
                    .tint(isRunning ? .red : .accentColor)

                    if micMode != .open {
                        talkButton
                    }

                    Button {
                        engine.sendNow()
                    } label: {
                        Label("Send Now", systemImage: "arrow.up.circle")
                    }
                    // No shortcut while the text field is focused — a bare-Space
                    // keyEquivalent would otherwise fire instead of typing a
                    // space. In gated mic modes Space belongs to the talk key
                    // (the NSEvent monitor above).
                    .keyboardShortcut((draftFieldFocused || micMode != .open) ? nil : KeyboardShortcut(.space, modifiers: []))
                    .buttonStyle(.glass)
                    .disabled(!isRunning)

                    Button {
                        engine.interrupt()
                    } label: {
                        Label("Interrupt", systemImage: "hand.raised.fill")
                    }
                    .buttonStyle(.glass)
                    .tint(.orange)
                    .disabled(!canInterrupt)

                    Spacer()

                    quickConfigControls
                }
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Message", text: $draftText, prompt: inputPrompt)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .focused($draftFieldFocused)
                        .onSubmit(sendTyped)

                    Button {
                        sendTyped()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.body.weight(.semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Talk button (push-to-talk / toggle modes)

    @ViewBuilder
    private var talkButton: some View {
        if micMode == .pushToTalk {
            talkLabel(viewModel.micOpen ? "Talking…" : "Hold to Talk")
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard isRunning, !talkButtonPressed else { return }
                            talkButtonPressed = true
                            engine.micPress()
                        }
                        .onEnded { _ in
                            talkButtonPressed = false
                            if isRunning { engine.micRelease() }
                        }
                )
        } else {
            Button {
                engine.micToggle()
            } label: {
                Label(viewModel.micOpen ? "Tap to Mute" : "Tap to Talk",
                      systemImage: viewModel.micOpen ? "mic.fill" : "mic.slash")
            }
            .buttonStyle(.glass)
            .tint(viewModel.micOpen ? .red : nil)
            .disabled(!isRunning)
        }
    }

    private func talkLabel(_ text: String) -> some View {
        Label(text, systemImage: viewModel.micOpen ? "mic.fill" : "mic")
            .foregroundStyle(viewModel.micOpen ? Color.red : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(viewModel.micOpen ? .regular.tint(.red.opacity(0.3)) : .regular, in: Capsule())
            .opacity(isRunning ? 1 : 0.5)
    }

    // MARK: - Per-chat quick config

    /// Changing either selector applies to the current chat only (the engine
    /// restarts with the session resumed); the settings sheet still controls
    /// the global defaults.
    private var quickConfigControls: some View {
        HStack(spacing: 8) {
            Picker(selection: micModeBinding) {
                ForEach(MicMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            } label: {
                Label("Mic", systemImage: "mic")
            }
            .pickerStyle(.menu)
            .fixedSize()

            Picker(selection: modelBinding) {
                ForEach(ModelCatalog.all) { choice in
                    Text(ModelCatalog.menuTitle(for: choice, default: model.preferences.defaultModel))
                        .tag(choice.id)
                }
            } label: {
                Label("Model", systemImage: "cpu")
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help(runningModelHint)

            Picker(selection: capabilityBinding) {
                ForEach(CapabilityLevel.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            } label: {
                Label("Capability", systemImage: "shield.lefthalf.filled")
            }
            .pickerStyle(.menu)
            .fixedSize()

            Button {
                showingFolderPicker = true
            } label: {
                Label(workspaceName, systemImage: "folder")
                    .lineLimit(1)
            }
            .buttonStyle(.glass)
            .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                var cfg = model.effectiveConfig
                cfg.workspaceDirectory = url.path
                model.applyToSelectedChat(cfg)
            }
        }
    }

    /// The menu has no separate "Default" row (it would list the default
    /// model twice): the row marked "(Default)" IS the follow-the-default
    /// row. So a chat that hasn't pinned a model reads as whichever model is
    /// currently the default, and picking that row stores nil — following the
    /// default — rather than pinning the same id.
    /// The rows name a tier, not a version — only the session's init event
    /// says which model actually answered. On hover, because the row itself
    /// has to stay short enough for the toolbar.
    private var runningModelHint: String {
        guard let active = viewModel.activeModel else {
            return "Model — confirmed once this chat starts a session."
        }
        return "Running \(active)"
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { model.effectiveConfig.model ?? model.preferences.defaultModel },
            set: { newID in
                var cfg = model.effectiveConfig
                let newModel = newID == model.preferences.defaultModel ? nil : newID
                guard cfg.model != newModel else { return }
                cfg.model = newModel
                model.applyToSelectedChat(cfg)
            }
        )
    }

    private var micModeBinding: Binding<MicMode> {
        Binding(
            get: { model.effectiveConfig.micMode },
            set: { newMode in
                var cfg = model.effectiveConfig
                guard cfg.micMode != newMode else { return }
                cfg.micMode = newMode
                model.applyToSelectedChat(cfg)
            }
        )
    }

    private var capabilityBinding: Binding<CapabilityLevel> {
        Binding(
            get: { model.effectiveConfig.capability },
            set: { newLevel in
                var cfg = model.effectiveConfig
                guard cfg.capability != newLevel else { return }
                cfg.capability = newLevel
                model.applyToSelectedChat(cfg)
            }
        )
    }

    private var workspaceName: String {
        guard let path = model.effectiveConfig.workspaceDirectory, !path.isEmpty else {
            return "No Folder"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private var inputPrompt: Text {
        switch viewModel.status {
        case .listening: return Text("Listening… or type a message")
        case .speaking: return Text("Speaking… type to interrupt")
        case .thinking: return Text("Thinking… type a message")
        default: return Text("Type a message…")
        }
    }

    private func sendTyped() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.sendText(trimmed)
        draftText = ""
    }
}

// MARK: - Sidebar

/// The `NavigationSplitView` sidebar: list of conversations, newest-updated
/// first, with a toolbar button to start a new chat and a context menu to
/// delete one. Selection drives `AppModel`, which swaps the live engine.
struct ConversationSidebarView: View {
    @EnvironmentObject private var model: AppModel

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedConversationID },
            set: { model.select($0) }
        )
    }

    var body: some View {
        List(selection: selection) {
            ForEach(model.sortedConversations) { conversation in
                ConversationRow(conversation: conversation)
                    .tag(conversation.id)
                    .contextMenu {
                        Button("Delete", role: .destructive) {
                            model.delete(conversation.id)
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Conversations")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.newConversation()
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(.glassProminent)
            }
        }
        .frame(minWidth: 240)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.displayTitle)
                    .font(.body)
                    .lineLimit(1)
                Text(conversation.updatedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .foregroundStyle(.secondary)
                .imageScale(.medium)
        }
        .padding(.vertical, 3)
    }
}

/// Shown in the detail column when no conversation is selected.
struct EmptyConversationView: View {
    var body: some View {
        ContentUnavailableView(
            "No Conversation Selected",
            systemImage: "bubble.left.and.bubble.right",
            description: Text("Select a conversation, or start a new one.")
        )
    }
}
