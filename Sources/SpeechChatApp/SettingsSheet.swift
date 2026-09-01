import SwiftUI
import SpeechChatCore

/// A form over a local draft of `ChatConfig`. Nothing is applied to the
/// running engine until the user taps Apply, which hands the draft back to
/// the caller (AppModel.apply) via `onApply`.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChatConfig
    /// Not part of `draft`: which model "Default" maps to is an app-level
    /// preference, not a property of this conversation's engine. It still
    /// travels with Apply like the rest of the form.
    @State private var draftDefaultModel: String
    /// Tool-permission rules are NOT part of the ChatConfig draft: they are
    /// global and take effect immediately, with no Apply and no engine swap.
    @ObservedObject var permissions: ToolPermissionStore

    /// What the selected chat's session reported it is actually running —
    /// read-only, and nil until that chat has started one.
    private let activeModel: String?

    private let onApply: (ChatConfig, String) -> Void
    private let onRevoke: (String) -> Void

    private static let engines = ["kokoro", "qwen", "apple"]

    init(
        config: ChatConfig,
        defaultModel: String,
        activeModel: String?,
        permissions: ToolPermissionStore,
        onRevoke: @escaping (String) -> Void,
        onApply: @escaping (ChatConfig, String) -> Void
    ) {
        _draft = State(initialValue: config)
        _draftDefaultModel = State(initialValue: defaultModel)
        self.activeModel = activeModel
        self.permissions = permissions
        self.onRevoke = onRevoke
        self.onApply = onApply
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Voice") {
                    Picker("TTS engine", selection: $draft.ttsEngine) {
                        ForEach(Self.engines, id: \.self) { engine in
                            Text(engine.capitalized).tag(engine)
                        }
                    }
                    TextField("Voice (engine default if empty)", text: voiceBinding)
                }

                Section {
                    Picker("Mic mode", selection: $draft.micMode) {
                        ForEach(MicMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Microphone")
                } footer: {
                    Text(micModeFootnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Timing") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Pause before send")
                            Spacer()
                            Text(String(format: "%.1fs", draft.pauseSeconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $draft.pauseSeconds, in: 0.2...3.0, step: 0.1)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Settle before sending")
                            Spacer()
                            Text(draft.sendSettleSeconds == 0
                                 ? "off"
                                 : String(format: "%.1fs", draft.sendSettleSeconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $draft.sendSettleSeconds, in: 0...2.0, step: 0.1)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("New-thought window")
                            Spacer()
                            Text(String(format: "%.1fs", draft.newThoughtSeconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $draft.newThoughtSeconds, in: 1.0...10.0, step: 0.5)
                    }
                }

                Section {
                    Toggle("Echo cancellation", isOn: $draft.echoCancellation)
                    Picker("Interrupting", selection: $draft.bargeIn) {
                        ForEach(BargeInMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Barge-in")
                } footer: {
                    Text(bargeInFootnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Auditory cues", isOn: $draft.auditoryCues)
                } header: {
                    Text("Feedback")
                } footer: {
                    // The old label listed every cue by name, which stopped
                    // fitting once the approval family arrived. The footer
                    // names the groups instead, and calls out the one cue
                    // that repeats — the only one anybody wonders about.
                    Text("Short sounds for session state, each turn, and tool approvals — including a soft tick while a tool is waiting on your answer, and different sounds for approved and denied.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Default model", selection: $draftDefaultModel) {
                        ForEach(ModelCatalog.all) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                    HStack {
                        Text("This chat is running")
                        Spacer()
                        Text(activeModel ?? "not started yet")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } header: {
                    Text("Model")
                } footer: {
                    Text(
                        "New chats start on this model, and so does every chat whose picker "
                        + "shows \"(Default)\" — this one right away, the others next time you "
                        + "open them. A single chat can be pointed somewhere else from the "
                        + "model picker above the message field.\n\n"
                        + "Each choice is a tier rather than a fixed version, so a chat always "
                        + "gets the newest model in it — the line above is the one this "
                        + "session actually got."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section {
                    HStack {
                        Text(workspaceLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(draft.workspaceDirectory == nil ? .secondary : .primary)
                        Spacer()
                        if draft.workspaceDirectory != nil {
                            Button("Clear") { draft.workspaceDirectory = nil }
                                .buttonStyle(.borderless)
                        }
                        Button("Choose…") { chooseWorkspace() }
                    }
                    Picker("Capability", selection: $draft.capability) {
                        ForEach(CapabilityLevel.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    DisclosureGroup("Private folders (\(draft.privateFolders.count)) — never readable") {
                        TextEditor(text: privateFoldersBinding)
                            .font(.system(.caption, design: .monospaced))
                            .frame(height: 96)
                        Button("Reset to defaults") {
                            draft.privateFolders = ChatConfig.defaultPrivateFolders
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                } header: {
                    Text("Claude's reach")
                } footer: {
                    Text(capabilityFootnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                toolPermissionsSection
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    onApply(draft, draftDefaultModel)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 440, height: 600)
    }

    /// The inspectable record the issue asks for: standing rules the user
    /// can revoke, plus what has actually been decided. Seeds the eventual
    /// permissions panel.
    @ViewBuilder
    private var toolPermissionsSection: some View {
        Section {
            if permissions.alwaysAllowed.isEmpty {
                Text("No tools are always allowed yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(permissions.alwaysAllowed.sorted(), id: \.self) { tool in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(PermissionAsk(
                                requestID: "", toolName: tool, displayName: tool, inputSummary: ""
                            ).friendlyName)
                            Text(tool)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Remove") { onRevoke(tool) }
                            .buttonStyle(.borderless)
                    }
                }
            }
            DisclosureGroup("Recent decisions (\(permissions.decisions.count))") {
                if permissions.decisions.isEmpty {
                    Text("Nothing decided yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(permissions.decisions.prefix(25)) { record in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(record.friendlyName)
                                    .font(.callout)
                                Text(record.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text(record.decision.displayName)
                                .font(.caption)
                                .foregroundStyle(record.decision.isAllow ? .secondary : Color.red)
                        }
                    }
                }
            }
        } header: {
            Text("Tool permissions")
        } footer: {
            Text(
                "Anything Claude isn't already allowed to use asks first, in the chat — "
                + "answer with the buttons or by saying yes or no. \"Always allow\" applies to "
                + "every conversation and persists across launches; removing a rule here "
                + "takes effect for conversations started afterwards."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var voiceBinding: Binding<String> {
        Binding(
            get: { draft.ttsVoice ?? "" },
            set: { draft.ttsVoice = $0.isEmpty ? nil : $0 }
        )
    }

    private var privateFoldersBinding: Binding<String> {
        Binding(
            get: { draft.privateFolders.joined(separator: "\n") },
            set: {
                draft.privateFolders = $0
                    .split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private var workspaceLabel: String {
        draft.workspaceDirectory.map { ($0 as NSString).abbreviatingWithTildeInPath }
            ?? "Workspace: launch directory"
    }

    private var micModeFootnote: String {
        switch draft.micMode {
        case .open:
            return "Always listening; a pause in your speech sends automatically."
        case .pushToTalk:
            return "Hold Space (or the talk button) while speaking; release to send. Space types instead only once you've started writing in the message field. An AirPods stem press toggles instead (hold is reserved by Siri)."
        case .toggle:
            return "Press Space, the talk button, or the AirPods stem to unmute; while unmuted it listens and sends on pauses like open mic. Press again to mute (anything pending is sent). Space types instead only once you've started writing in the message field."
        }
    }

    private var bargeInFootnote: String {
        switch draft.bargeIn {
        case .full:
            return "Talk over Claude to cut it off — a moment of sound is enough, so a reply stops almost as soon as you start. Best in a quiet room."
        case .speechOnly:
            return "Only recognized words interrupt, never noise alone. About a second and a half slower to react, but the TV and the dishwasher stop cutting Claude off."
        case .off:
            return "Nothing you say interrupts, and the mic is paused entirely while Claude speaks — so you also can't be misheard over its own voice. The Interrupt button, typing, and the talk key still cut in."
        }
    }

    private var capabilityFootnote: String {
        switch draft.capability {
        case .readOnly:
            return "Claude can read files in the workspace but cannot change anything or run commands."
        case .editWorkspace:
            return "Claude can edit files inside the workspace folder. Shell commands and everything outside stay blocked."
        case .fullAgent:
            return "Claude can edit files and run shell commands in the workspace. Use only in folders you trust it with."
        }
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use as Workspace"
        if panel.runModal() == .OK, let url = panel.url {
            draft.workspaceDirectory = url.path
        }
    }
}
