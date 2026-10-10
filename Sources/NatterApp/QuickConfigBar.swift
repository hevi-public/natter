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
    var quickConfigControls: some View {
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
                Label("Barge-in", concept: model.currentBargeIn == .off ? .bargeInOff : .bargeIn)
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

    private var workspaceName: String {
        guard let path = model.effectiveConfig.workspaceDirectory, !path.isEmpty else {
            return "No Folder"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}
