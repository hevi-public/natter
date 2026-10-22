import AppKit

// KeyMonitor (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: `installKeyMonitor`/`removeKeyMonitor` are called from
// ChatView.body's `.onAppear`/`.onDisappear`, and `handleSpaceKey` reads
// ChatView's own state (`draftText`, `draftFieldFocused`, `micMode`) plus the
// waker hook's `model`, so an extension keeps that plumbing exactly as it
// was.
extension ChatView {
    /// Space drives the mic in push-to-talk (hold) and toggle (press) modes.
    /// A local NSEvent monitor is the only way to see key-UP for the hold
    /// gesture — SwiftUI keyboard shortcuts fire on key-down only.
    func installKeyMonitor() {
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

    func removeKeyMonitor() {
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
        let running = liveVM.status.isRunning
        // isRenamingChat first: a chat-name field (sidebar row or the title
        // header) is NOT draftFieldFocused, and this monitor sees events
        // bound for it too — without the check, typing "my chat" loses the
        // space and toggles the microphone instead. The find field (natter#244)
        // is the same: a search for "two words" must not toggle the mic, and
        // unlike the draft it is empty when first focused, so it cannot be
        // allowed the draft's empty-means-talk-key exception.
        guard !model.isRenamingChat,
              !findFieldFocused,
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
}
