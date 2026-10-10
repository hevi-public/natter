import SwiftUI

// ControlsBar + TalkButton (plan §3 PR 7.3) — moved verbatim from
// ChatView.swift as an extension: reads `viewModel`/`model`/`engine`/
// `micMode` plus ChatView's own `draftText`/`draftFieldFocused`/
// `talkButtonPressed`, and calls into `quickConfigControls` (QuickConfigBar.swift).
extension ChatView {
    /// Running as far as the controls are concerned: the mirror says so AND no Stop
    /// is in flight or timed out. The mirror alone stays `.listening` until the
    /// engine's terminal frame drains, which is what made Stop look ignored (natter#43).
    var isRunning: Bool { viewModel.status.isRunning && model.stopPhase == .none }

    /// Stop was tapped and has not been confirmed yet: the button says so and takes
    /// no further taps.
    var isStopping: Bool { model.stopPhase == .stopping }

    var canInterrupt: Bool { viewModel.status.canInterrupt }

    var controlsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                // One row when the buttons, the pickers and the folder chip fit
                // side by side; the pickers on a second row when they do not
                // (ControlsRowLayout.swift).
                ControlsRowLayout {
                    actionButtons
                    quickConfigControls
                    folderChip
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

    /// Start/Stop, the Talk button in the gated mic modes, Send Now and
    /// Interrupt: the row's first subview, the same views in every arrangement.
    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                if isRunning {
                    model.stop()
                } else {
                    model.start()
                }
            } label: {
                if isStopping {
                    Label("Stopping…", systemImage: "stop.fill")
                } else {
                    Label(isRunning ? "Stop" : "Start", systemImage: isRunning ? "stop.fill" : "play.fill")
                }
            }
            .buttonStyle(.glass)
            .tint(isRunning || isStopping ? .red : .accentColor)
            .disabled(isStopping)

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

    // MARK: - Message field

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
