import SwiftUI
import SpeechChatCore

/// A form over a local draft of `ChatConfig`. Nothing is applied to the
/// running engine until the user taps Apply, which hands the draft back to
/// the caller (AppModel.apply) via `onApply`.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChatConfig

    private let onApply: (ChatConfig) -> Void

    private static let engines = ["kokoro", "qwen", "apple"]

    init(config: ChatConfig, onApply: @escaping (ChatConfig) -> Void) {
        _draft = State(initialValue: config)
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
                            Text("New-thought window")
                            Spacer()
                            Text(String(format: "%.1fs", draft.newThoughtSeconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $draft.newThoughtSeconds, in: 1.0...10.0, step: 0.5)
                    }
                }

                Section("Barge-in") {
                    Toggle("Echo cancellation", isOn: $draft.echoCancellation)
                    Toggle("Energy-based barge-in", isOn: $draft.energyBargeIn)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    onApply(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 420, height: 460)
    }

    private var voiceBinding: Binding<String> {
        Binding(
            get: { draft.ttsVoice ?? "" },
            set: { draft.ttsVoice = $0.isEmpty ? nil : $0 }
        )
    }
}
