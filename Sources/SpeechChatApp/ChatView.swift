import SwiftUI
import SpeechChatCore

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var engine: ChatEngine

    @State private var draftText = ""
    @State private var showingSettings = false
    @FocusState private var draftFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            transcriptScrollView

            if !engine.partialText.isEmpty {
                Text(engine.partialText)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, 6)
            }

            statusRow
                .padding(.top, 6)

            Divider()
                .padding(.vertical, 8)

            controlsRow
        }
        .padding()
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
            SettingsSheet(config: model.config) { newConfig in
                model.apply(config: newConfig)
            }
        }
    }

    // MARK: - Transcript

    private var transcriptScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(engine.transcript) { turn in
                        turnRow(turn)
                            .id(turn.id)
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: engine.transcript) { _, newValue in
                guard let last = newValue.last else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func turnRow(_ turn: ChatTurn) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                bubble(turn.text, tint: true)
            }
        case .assistant:
            HStack {
                bubble(turn.text, tint: false)
                Spacer(minLength: 48)
            }
        case .notice:
            HStack {
                Spacer()
                Text(turn.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func bubble(_ text: String, tint: Bool) -> some View {
        Text(text)
            .foregroundStyle(tint ? .white : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if tint {
                    shape.fill(Color.accentColor)
                } else {
                    shape.fill(.regularMaterial)
                }
            }
            .textSelection(.enabled)
    }

    // MARK: - Status

    private var statusRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var statusColor: Color {
        switch engine.status {
        case .idle: return .secondary
        case .starting: return .yellow
        case .listening: return .green
        case .thinking: return .orange
        case .speaking: return .blue
        case .failed: return .red
        }
    }

    private var statusLabel: String {
        switch engine.status {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    // MARK: - Controls

    private var isRunning: Bool {
        switch engine.status {
        case .idle, .failed: return false
        default: return true
        }
    }

    private var canInterrupt: Bool {
        switch engine.status {
        case .thinking, .speaking: return true
        default: return false
        }
    }

    private var controlsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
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

                Button {
                    engine.sendNow()
                } label: {
                    Label("Send Now", systemImage: "arrow.up.circle")
                }
                // No shortcut while the text field is focused — a bare-Space
                // keyEquivalent would otherwise fire instead of typing a space.
                .keyboardShortcut(draftFieldFocused ? nil : KeyboardShortcut(.space, modifiers: []))
                .disabled(!isRunning)

                Button {
                    engine.interrupt()
                } label: {
                    Label("Interrupt", systemImage: "hand.raised.fill")
                }
                .disabled(!canInterrupt)

                Spacer()
            }

            HStack(spacing: 8) {
                TextField("Type a message…", text: $draftText)
                    .textFieldStyle(.roundedBorder)
                    .focused($draftFieldFocused)
                    .onSubmit(sendTyped)

                Button {
                    sendTyped()
                } label: {
                    Image(systemName: "paperplane.fill")
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func sendTyped() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.sendText(trimmed)
        draftText = ""
    }
}
