import SwiftUI
import NatterProtocol

/// The placeholder over an empty transcript (natter#247): one line on what to
/// do first, and a compact line naming the model, folder and mic mode the chat
/// will use. `ChatView` shows it only while the transcript is empty and no
/// partial text is showing, so it goes with the first turn or with live speech,
/// whichever comes first.
///
/// Plain values rather than `AppModel`, so the sentences below are testable
/// without an app model. The pure static functions build the sentences and
/// decide whether it shows; this view only lays them out.
struct EmptyTranscriptView: View {
    let micMode: MicMode
    /// `ChatView.isRunning`: the session is up, so the Start button reads Stop.
    let isRunning: Bool
    let modelName: String?
    let folderName: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "waveform.and.mic")
                .font(.title2)
                // Decorative: without this, VoiceOver reads the symbol's name.
                .accessibilityHidden(true)
            Text("Start talking, or type a message")
                .font(.callout)
            Text(Self.howToTalk(micMode: micMode, isRunning: isRunning))
                .font(.caption)
            Text(Self.summary(model: modelName, folder: folderName, micMode: micMode))
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    // The statics below are `nonisolated`. `View` is `@MainActor`, so without this
    // they are inferred main-actor-isolated, and the tests, which call them
    // synchronously from a non-isolated context, crash at run time.
    /// One sentence on how to talk in this mic mode.
    ///
    /// The gated wording is `StatusCapsule.statusLabel`'s ("hold Space to talk",
    /// "press Space or the stem to talk"). It is copied, not shared, so the
    /// capsule stays as it is: if either side changes its wording, change both.
    /// Open mic reads differently. Once the session runs the mic is already
    /// open, and "press Start" already names the one button, so no prefix.
    nonisolated static func howToTalk(micMode: MicMode, isRunning: Bool) -> String {
        switch micMode {
        case .open:
            return isRunning
                ? "Natter is listening, so just start talking"
                : "Natter listens once you press Start"
        case .pushToTalk:
            return isRunning
                ? "Hold Space to talk"
                : "Press Start, then hold Space to talk"
        case .toggle:
            return isRunning
                ? "Press Space or the stem to talk"
                : "Press Start, then press Space or the stem to talk"
        }
    }

    /// "Model · folder · mic mode". A missing or empty model or folder is left
    /// out with its separator. The mic mode is never missing.
    nonisolated static func summary(model: String?, folder: String?, micMode: MicMode) -> String {
        [model, folder, micMode.displayName]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// The workspace's folder name, or nil when no folder is set. The empty
    /// check comes first: `URL(fileURLWithPath: "")` resolves to the current
    /// directory and would name a folder nobody chose.
    nonisolated static func folderName(workspaceDirectory: String?) -> String? {
        guard let path = workspaceDirectory, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Shown while the transcript is empty and nothing is being said yet. Partial
    /// text (the joined finals and volatile tail of live speech) hides it, so the
    /// placeholder never sits over speech that is already on screen. Pure, so the
    /// rule is tested without a view.
    nonisolated static func isShown(transcriptIsEmpty: Bool, partialText: String) -> Bool {
        transcriptIsEmpty && partialText.isEmpty
    }
}

// The overlay `ChatView` puts on its transcript. It lives here, beside the view
// it builds, the way StatusCapsule.swift and QuickConfigBar.swift each hold
// their part of `ChatView`.
extension ChatView {
    /// A plain `if`, with no transition and no animation, on purpose. An overlay
    /// sits beside the scroll view rather than inside it, so it cannot change
    /// the content or container heights that the transcript's FOLLOW rule
    /// watches (#31). It is hit-test-transparent, so a scroll over it still
    /// reaches the scroll view.
    @ViewBuilder
    var emptyTranscriptOverlay: some View {
        if EmptyTranscriptView.isShown(
            transcriptIsEmpty: viewModel.transcript.isEmpty,
            partialText: viewModel.partialText
        ) {
            EmptyTranscriptView(
                micMode: micMode,
                isRunning: isRunning,
                modelName: ModelCatalog.name(
                    for: model.effectiveConfig.model ?? model.preferences.defaultModel),
                folderName: EmptyTranscriptView.folderName(
                    workspaceDirectory: model.effectiveConfig.workspaceDirectory)
            )
            .allowsHitTesting(false)
        }
    }
}
