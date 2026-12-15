import NatterSpeech
import SwiftUI
import NatterApprovals
import NatterComposition
import NatterProtocol
import NatterStyle

/// A form over a local draft of `ChatConfig`. Nothing is applied to the
/// running engine until the user taps Apply, which hands the draft back to
/// the caller (AppModel.apply) via `onApply`.
///
/// Since ADR 0022, iteration 2b (2026-10-11) its buttons and its section
/// headers take their look from NatterStyle: glass on the buttons, a registry
/// symbol on each header. The form's own grouping is the system's and has no
/// glass of its own behind it, on purpose. What each control DOES is decided
/// here and nowhere else.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChatConfig
    /// Not part of `draft`: which model "Default" maps to is an app-level
    /// preference, not a property of this conversation's engine. It still
    /// travels with Apply like the rest of the form.
    @State private var draftDefaultModel: String
    /// Not part of `draft` either, for the same reason: whether Up/Down recall
    /// offers spoken messages is `AppPreferences.recallIncludesSpoken`. It
    /// travels with Apply, so Cancel discards it like everything else.
    @State private var draftRecallIncludesSpoken: Bool
    /// Not part of `draft` either: where Claude Code sessions are logged as
    /// notes is `session-notes.json` (`SessionNotesStore`), read by a Claude Code
    /// hook. The folder and the daily-notes folder are drafted apart, and the text
    /// is normalised only at Apply, so typing `Work/` is not cut back to `Work`.
    @State private var draftNotesVault: String?
    @State private var draftNotesDailyFolder: String
    /// What the sheet opened with: nil when natter has never been asked.
    private let initialSessionNotes: SessionNotesSettings?
    /// Tool-permission rules are NOT part of the ChatConfig draft: they are
    /// global and take effect immediately, with no Apply and no engine swap.
    @ObservedObject var permissions: PermissionRuleStore

    /// What the selected chat's session reported it is actually running —
    /// read-only, and nil until that chat has started one.
    private let activeModel: String?

    /// Everything Apply hands back. A struct rather than a growing list of
    /// closure parameters: it had three, all positional, before the notes folder.
    struct Applied {
        var config: ChatConfig
        var defaultModel: String
        var recallIncludesSpoken: Bool
        /// nil: leave `session-notes.json` as it is (see `appliedSessionNotes`).
        var sessionNotes: SessionNotesSettings?
    }

    private let onApply: (Applied) -> Void
    private let onRevoke: (String, HarnessKind) -> Void

    init(
        config: ChatConfig,
        defaultModel: String,
        recallIncludesSpoken: Bool,
        sessionNotes: SessionNotesSettings?,
        activeModel: String?,
        permissions: PermissionRuleStore,
        onRevoke: @escaping (String, HarnessKind) -> Void,
        onApply: @escaping (Applied) -> Void
    ) {
        _draft = State(initialValue: config)
        _draftDefaultModel = State(initialValue: defaultModel)
        _draftRecallIncludesSpoken = State(initialValue: recallIncludesSpoken)
        _draftNotesVault = State(initialValue: sessionNotes?.vault)
        _draftNotesDailyFolder = State(
            initialValue: sessionNotes?.dailyFolder ?? SessionNotesSettings.defaultDailyFolder)
        initialSessionNotes = sessionNotes
        self.activeModel = activeModel
        self.permissions = permissions
        self.onRevoke = onRevoke
        self.onApply = onApply
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("TTS engine", selection: $draft.ttsEngine) {
                        ForEach(TTSEngine.allCases, id: \.self) { engine in
                            Text(engine.rawValue.capitalized).tag(engine)
                        }
                    }
                    // "Voice (engine default if empty)" wrapped to two lines and said "Voice" twice
                    // under the Voice header; the default moved into the field as its prompt.
                    TextField("Voice name", text: voiceBinding, prompt: Text("Engine default"))
                } header: {
                    Label("Voice", concept: .voice).natterStyle(.sectionHeader)
                }

                Section {
                    Picker("Mic mode", selection: $draft.micMode) {
                        ForEach(MicMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    // Here because it is the one section about what you say; a section of its
                    // own would need a header symbol the registry does not have (2026-10-11).
                    Toggle("Recall spoken messages", isOn: $draftRecallIncludesSpoken)
                } header: {
                    Label("Microphone", concept: .micMode).natterStyle(.sectionHeader)
                } footer: {
                    // TODO(style-roles): every footer below is a `.footnote` literal (the audit's
                    // F15 bumped them from `.caption`); fonts and the text hierarchy are not
                    // tokenised yet.
                    Text(micModeFootnote + "\n\n" + recallFootnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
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
                            Text("New-thought window")
                            Spacer()
                            Text(String(format: "%.1fs", draft.newThoughtSeconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $draft.newThoughtSeconds, in: 1.0...10.0, step: 0.5)
                    }
                } header: {
                    Label("Timing", concept: .timing).natterStyle(.sectionHeader)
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
                    Label("Barge-in", concept: .bargeIn).natterStyle(.sectionHeader)
                } footer: {
                    Text(bargeInFootnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Auditory cues", isOn: $draft.auditoryCues)
                } header: {
                    Label("Feedback", concept: .auditoryCues).natterStyle(.sectionHeader)
                } footer: {
                    // The old label listed every cue by name, which stopped
                    // fitting once the approval family arrived. The footer
                    // names the groups instead, and calls out the one cue
                    // that repeats — the only one anybody wonders about.
                    Text("Short sounds for session state, each turn, and tool approvals — including a soft tick while a tool is waiting on your answer, and different sounds for approved and denied.")
                        .font(.footnote)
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
                    Label("Model", concept: .model).natterStyle(.sectionHeader)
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
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Section {
                    HStack {
                        Text(workspaceLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(draft.workspaceDirectory == nil ? .secondary : .primary)
                        Spacer()
                        // Two glass buttons side by side, grouped as the controls row groups its own.
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                if draft.workspaceDirectory != nil {
                                    Button("Clear") { draft.workspaceDirectory = nil }
                                        .natterStyle(.action, .glass)
                                        .controlSize(.small)
                                }
                                Button("Choose…") { chooseWorkspace() }
                                    .natterStyle(.action, .glass)
                                    .controlSize(.small)
                            }
                        }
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
                    Label("Claude's reach", concept: .reach).natterStyle(.sectionHeader)
                } footer: {
                    Text(capabilityFootnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                sessionNotesSection

                toolPermissionsSection
            }
            .formStyle(.grouped)

            Divider()

            // The controls row's grouping: one glass container, 8 pt apart, so the two buttons
            // read as a pair. Apply is the one commit action, so it is the prominent one.
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .natterStyle(.action, .glass)
                        .keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        onApply(Applied(
                            config: draft,
                            defaultModel: draftDefaultModel,
                            recallIncludesSpoken: draftRecallIncludesSpoken,
                            sessionNotes: Self.appliedSessionNotes(
                                initial: initialSessionNotes,
                                vault: draftNotesVault,
                                dailyFolder: draftNotesDailyFolder)))
                        dismiss()
                    }
                    .natterStyle(.action, .primary, .prominent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
        }
        .frame(width: 440)
        // A minimum and an ideal in place of a fixed 600 (UI audit F10): the ideal is the old height.
        .frame(minHeight: 480, idealHeight: 600)
    }

    /// Where Claude Code sessions are logged as notes (owner, 2026-12-15). After
    /// "Claude's reach" and apart from it: that section is what the agent may
    /// read and write, and this folder is written by a hook, not by the agent.
    @ViewBuilder
    private var sessionNotesSection: some View {
        Section {
            HStack {
                Text(notesVaultLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(draftNotesVault == nil ? .secondary : .primary)
                Spacer()
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if draftNotesVault != nil {
                            Button("Clear") { draftNotesVault = nil }
                                .natterStyle(.action, .glass)
                                .controlSize(.small)
                        }
                        Button("Choose…") { chooseNotesVault() }
                            .natterStyle(.action, .glass)
                            .controlSize(.small)
                    }
                }
            }
            TextField(
                "Daily notes folder", text: $draftNotesDailyFolder,
                prompt: Text(SessionNotesSettings.defaultDailyFolder))
                .disabled(draftNotesVault == nil)
        } header: {
            Label("Session notes", concept: .sessionNotes).natterStyle(.sectionHeader)
        } footer: {
            Text(sessionNotesFootnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// What Apply saves for the notes section. nil means "write nothing": the
    /// sheet opened with no `session-notes.json` and still has no folder, so the
    /// hook keeps its own setting. Once a file exists, every Apply hands back a
    /// value (a cleared folder is "off", not "not asked"); `AppModel` skips the
    /// write when it equals what is saved.
    nonisolated static func appliedSessionNotes(
        initial: SessionNotesSettings?, vault: String?, dailyFolder: String
    ) -> SessionNotesSettings? {
        guard initial != nil || vault != nil else { return nil }
        return SessionNotesSettings(vault: vault, dailyFolder: dailyFolder)
    }

    private var notesVaultLabel: String {
        if let vault = draftNotesVault { return (vault as NSString).abbreviatingWithTildeInPath }
        return initialSessionNotes == nil ? "Not set here" : "Off"
    }

    private var sessionNotesFootnote: String {
        guard let vault = draftNotesVault else {
            return initialSessionNotes == nil
                ? "Choose a folder, such as an Obsidian vault, to keep a note of every Claude Code session on this Mac in it, one note a day. Until one is chosen here, Claude Code's own setting applies, if it has one."
                : "Off: Claude Code sessions are not written down as notes."
        }
        let folder = SessionNotesSettings.normalizedDailyFolder(draftNotesDailyFolder)
        let path = ((vault as NSString).appendingPathComponent(folder) as NSString)
            .abbreviatingWithTildeInPath
        return "Every Claude Code session on this Mac, not only natter's, adds itself to the day's note in \(path), updated after each turn. A Claude Code hook writes the notes; natter only keeps the folder. A folder in Documents, Desktop or iCloud Drive may be out of reach for a session natter starts until natter is allowed into it."
    }

    private func chooseNotesVault() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use for Notes"
        if panel.runModal() == .OK, let url = panel.url {
            draftNotesVault = url.path
        }
    }

    /// The inspectable record the issue asks for: standing rules the user
    /// can revoke, plus what has actually been decided. Seeds the eventual
    /// permissions panel.
    @ViewBuilder
    private var toolPermissionsSection: some View {
        Section {
            if standingRules.isEmpty {
                Text("No tools are always allowed yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(standingRules) { rule in
                    let tool = rule.toolName
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(PermissionAsk(
                                requestID: "", toolName: tool, displayName: tool, inputSummary: ""
                            ).friendlyName)
                            // The agent the rule was granted to: it lets that
                            // agent through and no other (ADR 0023 decision 8).
                            Text("\(rule.harness.displayName) · \(tool)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Remove") { onRevoke(tool, rule.harness) }
                            .natterStyle(.action, .destructive, .glass)
                            .controlSize(.small)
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
            Label("Tool permissions", concept: .toolPermissions).natterStyle(.sectionHeader)
        } footer: {
            Text(
                "Anything Claude isn't already allowed to use asks first, in the chat — "
                + "answer with the buttons or by saying yes or no. \"Always allow\" applies to "
                + "every conversation with the same agent and persists across launches; removing a rule here "
                + "takes effect for conversations started afterwards."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    /// One "always allow" rule as the list shows it.
    nonisolated struct StandingRule: Identifiable, Equatable, Sendable {
        var harness: HarnessKind
        var toolName: String
        var id: String { "\(harness.rawValue)/\(toolName)" }
    }

    /// Every agent's rules, Claude Code's first, each agent's by tool name.
    nonisolated static func standingRules(_ byAgent: [HarnessKind: Set<String>]) -> [StandingRule] {
        HarnessKind.allCases.flatMap { harness in
            (byAgent[harness] ?? []).sorted().map { StandingRule(harness: harness, toolName: $0) }
        }
    }

    private var standingRules: [StandingRule] { Self.standingRules(permissions.alwaysAllowedByAgent) }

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

    private var recallFootnote: String {
        draftRecallIncludesSpoken
            ? "Up in an empty message field steps back through what you've sent in this chat, spoken or typed, and Down steps forward again."
            : "Up in an empty message field steps back through what you've typed in this chat, skipping what you said, and Down steps forward again."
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
            return "Claude asks before every edit, shell command, or other action that needs permission — nothing is pre-approved."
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
