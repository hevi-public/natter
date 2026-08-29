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
    /// Seeded at the bottom edge so a chat opens on its newest turn — this
    /// view's identity is the conversation id (SpeechChatApp.swift), so the
    /// seed re-applies on every chat switch, not just at launch.
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isPinnedToBottom = true
    @State private var keyMonitor: Any?
    @State private var talkButtonPressed = false
    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @FocusState private var draftFieldFocused: Bool
    @FocusState private var titleFieldFocused: Bool

    private var micMode: MicMode { model.effectiveConfig.micMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            chatTitleHeader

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

    // MARK: - Chat title

    /// True while this chat's titler is running.
    private var isTitling: Bool {
        model.selectedConversationID.map(model.isTitling) ?? false
    }

    /// The open chat's name, editable in place. The detail pane previously
    /// showed nothing identifying the conversation you were in.
    private var chatTitleHeader: some View {
        HStack(spacing: 6) {
            if isEditingTitle {
                TextField("Chat name", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(.headline)
                    .focused($titleFieldFocused)
                    .onSubmit(commitTitleEdit)
                    .onKeyPress(.escape) { cancelTitleEdit(); return .handled }
            } else if isTitling {
                // The name on screen is the one being replaced. Showing it
                // through the call and then swapping reads as a glitch — say
                // what is happening instead.
                Text("Naming…")
                    .font(.headline)
                    .italic()
                    .foregroundStyle(.secondary)
                ProgressView()
                    .controlSize(.small)
                Spacer()
            } else {
                Text(model.selectedConversation?.displayTitle ?? "")
                    .font(.headline)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: beginTitleEdit)

                Button(action: beginTitleEdit) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Rename this chat")

                // `sparkles` rather than a robot: it is the platform's own
                // "generate this for me" mark, and the pencil beside it keeps
                // meaning the manual edit.
                Button(action: regenerateTitle) {
                    Image(systemName: "sparkles")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Name this chat automatically")
                .disabled(model.selectedConversation?.titlingSlice == nil)

                Spacer()
            }
        }
        .padding(.bottom, 8)
        .onChange(of: titleFieldFocused) { _, focused in
            model.isRenamingChat = focused
            if !focused { commitTitleEdit() }   // click-away commits, Finder-style
        }
        .onDisappear {
            // Never leave the flag stuck true — it gates the talk key. Guarded
            // so tearing this view down (an engine swap rebuilds ChatView by
            // .id) can't clear a SIDEBAR rename's claim on the same flag.
            if isEditingTitle { cancelTitleEdit() }
        }
    }

    private func beginTitleEdit() {
        guard let convo = model.selectedConversation else { return }
        titleDraft = convo.title
        isEditingTitle = true
        // Focus one runloop turn later: set in the same update pass that
        // creates the field, SwiftUI drops it and the field stays inert.
        Task { @MainActor in titleFieldFocused = true }
    }

    private func commitTitleEdit() {
        guard isEditingTitle, let id = model.selectedConversationID else { return }
        isEditingTitle = false
        titleFieldFocused = false
        model.isRenamingChat = false
        model.rename(id, to: titleDraft)
    }

    private func cancelTitleEdit() {
        isEditingTitle = false
        titleFieldFocused = false
        model.isRenamingChat = false
    }

    /// force: the user asked for a name explicitly, so this may replace one
    /// they typed.
    private func regenerateTitle() {
        guard let id = model.selectedConversationID else { return }
        model.regenerateTitle(id, force: true)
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
        // isRenamingChat first: a chat-name field (sidebar row or the title
        // header) is NOT draftFieldFocused, and this monitor sees events
        // bound for it too — without the check, typing "my chat" loses the
        // space and toggles the microphone instead.
        guard !model.isRenamingChat,
              micMode.isGated, running,
              !draftFieldFocused || draftText.isEmpty,
              event.keyCode == 49 /* space */,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return event }
        switch event.type {
        case .keyDown:
            guard !event.isARepeat else { return nil }
            if micMode.isHoldToTalk {
                liveEngine.micPress()
            } else {
                liveEngine.micToggle()
            }
        case .keyUp:
            if micMode.isHoldToTalk { liveEngine.micRelease() }
        default:
            break
        }
        return nil
    }

    // MARK: - Transcript

    private var transcriptScrollView: some View {
        GeometryReader { outer in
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
            .scrollPosition($scrollPosition)
            // FOLLOW. Keyed on the layout SETTLING AT A NEW SIZE rather than on
            // the transcript value: that single rule covers streamed deltas, new
            // turns, window resizes and the partial/approval slots resizing the
            // viewport — and it runs after layout, so the bottom it scrolls to is
            // the real one (scrolling from onChange(of: transcript) targeted the
            // pre-growth geometry and always landed short).
            // Observing only the two heights — never the offset — keeps the rule
            // from re-triggering on the scroll it just performed. That is
            // necessary but NOT sufficient, hence the hop below.
            .onScrollGeometryChange(for: TranscriptMetrics.self) {
                TranscriptMetrics(content: $0.contentSize.height, container: $0.containerSize.height)
            } action: { _, _ in
                guard isPinnedToBottom else { return }
                // OUT OF THE LAYOUT PASS (issue #31). This action runs inside
                // NSHostingView.layout() — confirmed by dumping the stack from
                // in here. Writing `scrollPosition` at this point dirties the
                // pass that is currently running, so AppKit lays out again; the
                // re-run observes a height that has changed underneath it
                // (measured: the container alternating between two values 30pt
                // apart while an insertion animates), so this fires again, and
                // again. Measured in a harness: 94 re-entries in a single pass
                // driven by the transcript's own insertion animation, 267 once
                // approval cards are also animating the viewport. That trips
                // AppKit's runaway-layout guard, which throws an NSException
                // that AppKit's own handler turns into a deliberate trap —
                // recorded as EXC_BREAKPOINT / SIGTRAP, roughly 13 minutes into
                // a chat. Note the harness reproduction is stochastic and
                // sensitive to the surrounding view structure: an independent
                // reviewer's harness could not reproduce it at all, so treat
                // those two figures as this harness's, not as constants.
                //
                // Deferring the write is the whole fix. The choice of
                // `DispatchQueue.main.async` over `Task { @MainActor }` is NOT
                // load-bearing: measured, the two drain on the same runloop
                // turns, interleaved. (An earlier revision claimed runloop
                // dispatch survives the freeze family where MainActor jobs
                // starve. That was not established, and the freeze evidence in
                // EventLoopWaker concerns the VM pump — a task suspended on an
                // AsyncStream — which is not the same thing as a one-shot
                // main-queue enqueue. Do not rely on a difference here.)
                //
                // THE TRADE, since deferring is not free: before this, the
                // scroll happened synchronously inside the layout pass that
                // EventLoopWaker forces from event dispatch, so it kept up even
                // while the main queue was starved. Now it rides the main queue,
                // which the waker drains at ~4Hz during a freeze. Following is
                // therefore degraded rather than stalled in that regime — an
                // acceptable price for not crashing, but it IS a change.
                //
                // Not coalesced behind an "already queued" flag. To be clear
                // about why, since an earlier revision gave a wrong reason: a
                // latch cleared first thing inside the hop self-heals as soon
                // as the queue drains, so it does NOT risk disabling the follow
                // for good — a permanent wedge would need a main queue that
                // never drains, under which this version is equally dead. The
                // latch is simply not worth its own explanation: it cuts hops
                // ~7x (measured 549-576 down to 79-90) with layout work
                // indistinguishable either way (~1000 entries in both). Same
                // outcome, fewer moving parts.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Re-read rather than trusted from queue time — a user
                        // scroll landing in between must not be yanked back to
                        // the bottom.
                        guard isPinnedToBottom else { return }
                        scrollPosition.scrollTo(edge: .bottom)
                    }
                }
            }
            // UNPIN, signal 1 of 2: the scroll phase. Only a person's scroll may
            // move the pin. Geometry alone CANNOT be used here — measured: while
            // a reply streams, the offset lags the content it is chasing and the
            // turn-insertion animation briefly walks it backwards, so "not at the
            // bottom with the heights holding still" describes an ordinary
            // mid-follow frame just as well as a user scroll. That is the old
            // code's bug: it unpinned itself ~2s into the first reply and the
            // follow never came back.
            .onScrollPhaseChange { oldPhase, newPhase, context in
                guard newPhase.isUserDriven || (newPhase == .idle && oldPhase.isUserDriven) else { return }
                isPinnedToBottom = context.geometry.isAtBottom
            }
            // UNPIN, signal 2 of 2: SwiftUI's own "the user took the wheel" flag,
            // in case AppKit reports no user-driven phase for some input device.
            // Safe to add precisely because it is inert while the app scrolls —
            // measured at zero of every geometry frame across a streamed
            // conversation — so it cannot reintroduce the self-unpin above.
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                guard scrollPosition.isPositionedByUser,
                      old.contentSize.height == new.contentSize.height,
                      old.containerSize.height == new.containerSize.height else { return }
                // Same layout-pass hazard as the FOLLOW rule above: this action
                // also runs inside NSHostingView.layout(), and `isPinnedToBottom`
                // drives both an overlay and an animation, so writing it from
                // here dirties the pass that is running. It does not run away
                // today — the observed value is the whole geometry, so a
                // re-layout that changes nothing does not re-fire it — but
                // depending on that is precisely the reasoning that produced
                // #31. Hopped for the same reason, so this file does not
                // contradict itself sixty lines apart.
                //
                // `isAtBottom` is read now rather than inside the hop: the
                // question this rule answers is where the user left the scroll
                // at the moment they stopped, not where it happens to be a
                // runloop turn later.
                let atBottom = new.isAtBottom
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { isPinnedToBottom = atBottom }
                }
            }
            .onChange(of: viewModel.transcript) { _, _ in
                // Render-leg confirmation: this closure runs inside a SwiftUI
                // update transaction, so reaching it proves the view graph
                // consumed the applied transcript. Unconditional — and no longer
                // shared with the scroll, which the FOLLOW rule above owns.
                viewModel.noteRenderPass()
            }
            .onAppear { scrollPosition.scrollTo(edge: .bottom) }
            .overlay(alignment: .bottomTrailing) {
                if !isPinnedToBottom && !viewModel.transcript.isEmpty {
                    jumpToBottomButton
                        .padding(10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            // The overlay's transition needs a driver; nothing else animates
            // this state, so without it the button popped in and out.
            .animation(.easeOut(duration: 0.15), value: isPinnedToBottom)
        }
    }

    private var jumpToBottomButton: some View {
        Button {
            // Un-animated on purpose. Both unpin signals should filter an
            // animated jump out, but an animated one walks the offset across
            // frames that look exactly like a user scroll if either ever fails
            // to — and this is the same instant jump the streaming follow makes,
            // so the two agree rather than needing to be told apart.
            scrollPosition.scrollTo(edge: .bottom)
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
        case .starting, .installing, .thinking:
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
        case .installing(let detail): return detail
        case .listening:
            guard !micMode.isGated || viewModel.micOpen else {
                return micMode.isHoldToTalk
                    ? "Mic off — hold Space to talk"
                    : "Mic muted — press Space or the stem to talk"
            }
            return "Listening"
        case .thinking:
            return viewModel.bargeIn == .off ? "Thinking… — mic ignored" : "Thinking…"
        case .speaking:
            // Without this the muted mic reads as a bug ("it stopped hearing
            // me") rather than the setting the user chose.
            return viewModel.bargeIn == .off ? "Speaking — mic paused" : "Speaking"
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

                    if micMode.isGated {
                        talkButton
                    }

                    Button {
                        engine.sendNow()
                    } label: {
                        Label("Send Now", systemImage: "arrow.up.circle")
                    }
                    // No shortcut while any text field is focused — the draft
                    // field or a chat-name field — since a bare-Space
                    // keyEquivalent would otherwise fire instead of typing a
                    // space. In gated mic modes Space belongs to the talk key
                    // (the NSEvent monitor above).
                    .keyboardShortcut(
                        (draftFieldFocused || model.isRenamingChat || micMode.isGated)
                            ? nil : KeyboardShortcut(.space, modifiers: [])
                    )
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
        if micMode.isHoldToTalk {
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
            // Deliberately in the always-visible controls row rather than the
            // settings sheet: this is the switch you reach for the moment the
            // room gets noisy, mid-reply (issue #18). It is also the only one
            // here that does NOT rebuild the engine.
            Picker(selection: bargeInBinding) {
                ForEach(BargeInMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            } label: {
                Label("Barge-in",
                      systemImage: model.currentBargeIn == .off ? "ear.slash" : "ear")
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help(bargeInHint)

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

    private var bargeInBinding: Binding<BargeInMode> {
        Binding(
            get: { model.currentBargeIn },
            set: { newMode in
                guard model.currentBargeIn != newMode else { return }
                model.setBargeIn(newMode)
            }
        )
    }

    private var bargeInHint: String {
        switch model.currentBargeIn {
        case .full: return "Talking over Claude interrupts it (⌘B to turn off)"
        case .speechOnly: return "Only recognized words interrupt, not noise (⌘B to turn off)"
        case .off: return "Claude finishes its reply; the mic is paused while it speaks (⌘B to turn back on)"
        }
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

// MARK: - Scroll-follow support

/// The only two numbers the transcript's follow rule reacts to. Deliberately
/// excludes `contentOffset`: including it would make every programmatic scroll
/// retrigger the scroll that caused it.
private struct TranscriptMetrics: Equatable {
    var content: CGFloat
    var container: CGFloat
}

private extension ScrollPhase {
    /// Phases a person causes. `.animating` — a programmatic scroll — is
    /// deliberately absent: the pin must never be re-derived from geometry the
    /// view itself is in the middle of changing.
    var isUserDriven: Bool {
        self == .tracking || self == .interacting || self == .decelerating
    }
}

private extension ScrollGeometry {
    /// Within a bubble's worth of the end of the content. `visibleRect` is used
    /// rather than `contentOffset` + `containerSize` because it already accounts
    /// for the scroll view's content insets.
    var isAtBottom: Bool {
        visibleRect.maxY >= contentSize.height - 40
    }
}

// MARK: - Sidebar

/// The `NavigationSplitView` sidebar: list of conversations, newest-updated
/// first, with a toolbar button to start a new chat and a context menu to
/// rename or delete one. Selection drives `AppModel`, which swaps the live
/// engine.
struct ConversationSidebarView: View {
    @EnvironmentObject private var model: AppModel

    /// The row currently being renamed, if any, and the text being typed
    /// into it. One draft for the whole list — only one row edits at a time.
    @State private var renamingID: UUID?
    @State private var draftName = ""
    @FocusState private var nameFieldFocused: Bool

    /// The row a Delete gesture is waiting on confirmation for. One slot for
    /// the whole list (same reasoning as `draftName`) — and the dialog hangs
    /// off the List, not the rows, so there is one of it rather than one per
    /// conversation.
    @State private var pendingDeletion: Conversation?

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedConversationID },
            set: { model.select($0) }
        )
    }

    private var deletionConfirmationShown: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    var body: some View {
        List(selection: selection) {
            ForEach(model.sortedConversations) { conversation in
                ConversationRow(
                    conversation: conversation,
                    isRenaming: renamingID == conversation.id,
                    isTitling: model.isTitling(conversation.id),
                    draftName: $draftName,
                    focused: $nameFieldFocused,
                    onCommit: commitRename,
                    onCancel: cancelRename
                )
                    .tag(conversation.id)
                    .contextMenu {
                        Button("Rename") { beginRename(conversation) }
                        // force: this is the one gesture allowed to replace a
                        // name the user typed — they just asked for it.
                        Button("Name Automatically") {
                            model.regenerateTitle(conversation.id, force: true)
                        }
                        .disabled(conversation.titlingSlice == nil)
                        Button("Delete", role: .destructive) {
                            pendingDeletion = conversation
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Conversations")
        .confirmationDialog(
            deletionTitle,
            isPresented: deletionConfirmationShown,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { conversation in
            Button("Delete", role: .destructive) { confirmDeletion(conversation) }
            Button("Cancel", role: .cancel) {}
        } message: { conversation in
            Text(deletionMessage(for: conversation))
        }
        .onChange(of: nameFieldFocused) { _, focused in
            model.isRenamingChat = focused
            if !focused { commitRename() }   // click-away commits, Finder-style
        }
        .onDisappear {
            // Never leave the flag stuck true — it gates the talk key. Guarded
            // so this can't clear the in-chat header's claim on the same flag.
            if renamingID != nil { cancelRename() }
        }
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

    private func beginRename(_ conversation: Conversation) {
        commitRename()   // a rename in flight on another row lands first
        draftName = conversation.title
        renamingID = conversation.id
        // Focus one runloop turn later: set in the same update pass that
        // creates the field, SwiftUI drops it inside a List.
        Task { @MainActor in nameFieldFocused = true }
    }

    private func commitRename() {
        guard let id = renamingID else { return }
        renamingID = nil
        nameFieldFocused = false
        model.isRenamingChat = false
        model.rename(id, to: draftName)
    }

    private func cancelRename() {
        renamingID = nil
        nameFieldFocused = false
        model.isRenamingChat = false
    }

    // MARK: - Delete

    /// Read outside the dialog's `presenting:` closure, so it has to tolerate
    /// a nil pending row — SwiftUI evaluates the modifier on every update,
    /// dialog shown or not. `displayTitle` keeps an unnamed chat from reading
    /// as an empty pair of quotes.
    private var deletionTitle: String {
        guard let conversation = pendingDeletion else { return "" }
        return "Delete “\(conversation.displayTitle)”?"
    }

    /// The running-session sentence only appears for the live chat: there is
    /// only ever ONE engine and it belongs to the selected conversation, so
    /// any other row has nothing to stop. `AppModel.delete` stops it before
    /// removing the record.
    private func deletionMessage(for conversation: Conversation) -> String {
        let base = "Its transcript and this chat’s own settings go with it. This can’t be undone."
        return isRunning(conversation) ? "The running session will be stopped first. " + base : base
    }

    /// Matched case by case rather than `!= .idle` so a `.failed` engine —
    /// which has nothing left to stop — is not described as running.
    private func isRunning(_ conversation: Conversation) -> Bool {
        guard conversation.id == model.selectedConversationID,
              let status = model.viewModel?.status
        else { return false }
        switch status {
        case .starting, .installing, .listening, .thinking, .speaking: return true
        case .idle, .failed: return false
        }
    }

    private func confirmDeletion(_ conversation: Conversation) {
        // A rename in flight on THIS row would otherwise commit as a write
        // against a UUID that no longer exists a moment later. Cancelling
        // here also releases `isRenamingChat` without relying on the focus
        // teardown that removing the row happens to trigger.
        if renamingID == conversation.id { cancelRename() }
        pendingDeletion = nil
        model.delete(conversation.id)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    let isRenaming: Bool
    let isTitling: Bool
    @Binding var draftName: String
    @FocusState.Binding var focused: Bool
    let onCommit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("Chat name", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .focused($focused)
                        .onSubmit(onCommit)
                        .onKeyPress(.escape) { onCancel(); return .handled }
                } else if isTitling {
                    Text("Naming…")
                        .font(.body)
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    Text(conversation.displayTitle)
                        .font(.body)
                        .lineLimit(1)
                }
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
