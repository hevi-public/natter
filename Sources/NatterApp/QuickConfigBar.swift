import SwiftUI
import NatterProtocol
import NatterStyle

// QuickConfigBar (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: reads `model`/`viewModel` plus ChatView's own
// `showingFolderPicker`, and is called from `controlsRow` (ControlsBar.swift).
extension ChatView {
    /// Changing either selector applies to the current chat only (the engine
    /// restarts with the session resumed); the settings sheet still controls
    /// the global defaults.
    ///
    /// The pickers with their words while that fits, with only their icons
    /// (the word moves to the tooltip) when it does not. `ControlsRowLayout`
    /// decides whether they share the buttons' row, and then offers this the
    /// width it has; natter#246.
    var quickConfigControls: some View {
        ViewThatFits(in: .horizontal) {
            quickConfigPickers(compact: false)
            quickConfigPickers(compact: true)
        }
    }

    func quickConfigPickers(compact: Bool) -> some View {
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
                // `ear.slash` is not an SF Symbol (an empty icon slot, found 2026-10-10): the
                // registry draws barge-in off as `ear` with a slash laid over it (ADR 0022).
                pickerLabel("Barge-in", concept: model.currentBargeIn == .off ? .bargeInOff : .bargeIn,
                            compact: compact)
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: !compact, vertical: true)
            .help(bargeInHint)

            Picker(selection: micModeBinding) {
                ForEach(MicMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            } label: {
                pickerLabel("Mic", systemImage: "mic", compact: compact)
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: !compact, vertical: true)
            .help("Mic mode: open mic, push to talk or toggle")

            // Which agent answers this chat (ADR 0023). Same menu style as its
            // neighbours; changing it restarts the engine like they do, and
            // starts a new agent session (`AppModel.applyToSelectedChat`).
            Picker(selection: harnessBinding) {
                ForEach(HarnessKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            } label: {
                pickerLabel("Agent", systemImage: "sparkles", compact: compact)
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: !compact, vertical: true)
            .help("Agent: \(agentName) answers this chat. Switching starts a new session with the other agent")

            // The catalog is Claude's. Copilot runs the model its own settings
            // name (ADR 0023 decision 6), so the menu is shown but inert there.
            Picker(selection: modelBinding) {
                ForEach(ModelCatalog.all) { choice in
                    Text(ModelCatalog.menuTitle(for: choice, default: model.preferences.defaultModel))
                        .tag(choice.id)
                }
            } label: {
                pickerLabel("Model", systemImage: "cpu", compact: compact)
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: !compact, vertical: true)
            .disabled(model.effectiveConfig.harness != .claudeCLI)
            .help(runningModelHint)

            Picker(selection: capabilityBinding) {
                // Copilot offers no Full agent (`HarnessKind.capabilityLevels`).
                ForEach(model.effectiveConfig.harness.capabilityLevels) { level in
                    Text(level.displayName).tag(level)
                }
            } label: {
                pickerLabel("Capability", systemImage: "shield.lefthalf.filled", compact: compact)
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: !compact, vertical: true)
            .help("Capability: how much \(agentName) may do without asking")
        }
    }

    /// The workspace folder. A glass chip like the action buttons, not a menu,
    /// so `ControlsRowLayout` keeps it with them when the pickers drop to their
    /// own row.
    var folderChip: some View {
        Button {
            showingFolderPicker = true
        } label: {
            // When the chip has to give way (the layout offers it only what the
            // buttons leave), the name is shortened in the middle: the end of a
            // path is the part that tells folders apart. Full path on hover.
            Label {
                Text(workspaceName).truncationMode(.middle)
            } icon: {
                Image(systemName: "folder")
            }
            .lineLimit(1)
        }
        .buttonStyle(.glass)
        .help(workspaceHelp)
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            var cfg = model.effectiveConfig
            cfg.workspaceDirectory = url.path
            model.applyToSelectedChat(cfg)
        }
    }

    /// The word and the icon, or the icon alone. `.iconOnly` keeps the title as
    /// the accessibility label.
    @ViewBuilder
    private func pickerLabel(_ title: String, systemImage: String, compact: Bool) -> some View {
        if compact {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    /// The same for a concept's icon (ADR 0022), for a look no `systemImage` names:
    /// barge-in off is `ear` with a slash laid over it.
    @ViewBuilder
    private func pickerLabel(_ title: String, concept: Concept, compact: Bool) -> some View {
        if compact {
            Label(title, concept: concept).labelStyle(.iconOnly)
        } else {
            Label(title, concept: concept)
        }
    }

    private var workspaceHelp: String {
        guard let path = model.effectiveConfig.workspaceDirectory, !path.isEmpty else {
            return "Choose the folder Claude works in"
        }
        return path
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
        guard model.effectiveConfig.harness == .claudeCLI else {
            return "Model — GitHub Copilot uses the model set in Copilot's own settings."
        }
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

    private var agentName: String { model.effectiveConfig.harness.displayName }

    private var harnessBinding: Binding<HarnessKind> {
        Binding(
            get: { model.effectiveConfig.harness },
            set: { newKind in
                var cfg = model.effectiveConfig
                guard cfg.harness != newKind else { return }
                cfg.harness = newKind
                // A chat at Full agent that moves to Copilot drops to Edit,
                // the widest level Copilot offers; it does not come back by
                // itself when the chat returns to Claude.
                cfg.capability = newKind.clamped(cfg.capability)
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

    /// Per-device since ADR 0011, so this picker now changes the mic mode for
    /// every conversation rather than only this one. Same control, same place,
    /// same engine rebuild — what changed is the scope, and the scope was already
    /// what the user meant: "I am somewhere I can't talk freely" is a fact about
    /// where they are sitting.
    private var micModeBinding: Binding<MicMode> {
        Binding(
            get: { model.effectiveConfig.micMode },
            set: { model.setMicMode($0) }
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

    /// The same folder rule as the empty-chat placeholder (natter#247), so the
    /// two cannot disagree about what a folder is called.
    private var workspaceName: String {
        EmptyTranscriptView.folderName(
            workspaceDirectory: model.effectiveConfig.workspaceDirectory) ?? "No Folder"
    }
}
