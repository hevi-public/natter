import SwiftUI

// FindBar (natter#244) — the strip above the transcript that ⌘F opens: a text
// field, "3 of 12", previous and next, and close. An extension of ChatView like
// the other per-concern files (`ChatTitleHeader.swift`): it reads and writes
// `find` and `findFieldFocused`, which `ChatView` declares.
extension ChatView {
    /// A sibling of the transcript in `ChatView`'s stack, not part of its scroll
    /// view: the scroll rules in `TranscriptViewKit` never see it. Its height is
    /// constant (one line, a fixed frame, digits that do not change width), so
    /// it can move the transcript's container once, when it appears or goes,
    /// and never again; a sibling whose height followed streamed text is what
    /// drove issue #31's runaway layout (`LayoutLoopProbe`).
    func findBar(_ found: TranscriptSearch.Found) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("Find in conversation", text: findQuery)
                .textFieldStyle(.plain)
                .focused($findFieldFocused)
                // Return steps forward and Shift-Return back, the Find convention.
                // The key press sees a Return before the submit does, and handling
                // it keeps the submit from also firing (synthetic key events in a
                // scratch harness, 2026-10-10: one step per press, either way).
                // Shift is read there because the submit action cannot see it:
                // by then `NSApp.currentEvent` did not carry the Return's Shift.
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    stepFromField(.previous)
                    return .handled
                }
                .onSubmit { stepFromField(.next) }
                .onKeyPress(.escape) { closeFind(); return .handled }

            Text(findCountText(found))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 72, alignment: .trailing)

            Button { find.step(.previous) } label: {
                Image(systemName: "chevron.up")
            }
            .help("Previous match (⇧⌘G)")
            .accessibilityLabel("Previous match")
            .disabled(found.count == 0)

            Button { find.step(.next) } label: {
                Image(systemName: "chevron.down")
            }
            .help("Next match (⌘G)")
            .accessibilityLabel("Next match")
            .disabled(found.count == 0)

            Button { closeFind() } label: {
                Image(systemName: "xmark")
            }
            .help("Close (Esc)")
            .accessibilityLabel("Close find")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 8)
    }

    /// The field's text, routed through `find` so a typed character settles the
    /// current match in the same step rather than one render later.
    private var findQuery: Binding<String> {
        Binding(get: { find.query }, set: { find.setQuery($0) })
    }

    /// "3 of 12"; "No matches" when something is typed and nothing matches;
    /// nothing while the field is empty.
    private func findCountText(_ found: TranscriptSearch.Found) -> String {
        guard !find.query.isEmpty else { return "" }
        guard let position = found.position else { return "No matches" }
        return "\(position) of \(found.count)"
    }

    private func stepFromField(_ direction: TranscriptSearch.Direction) {
        find.step(direction)
        // A submit can drop the field's focus; Return Return Return must keep
        // stepping. Set one runloop turn later, as `beginTitleEdit` does.
        Task { @MainActor in findFieldFocused = true }
    }

    private func closeFind() {
        find.close()
        findFieldFocused = false
    }
}
