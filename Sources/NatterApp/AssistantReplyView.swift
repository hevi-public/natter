import SwiftUI

/// An assistant reply laid out from its Markdown (natter#188), without what it
/// holds for the ear alone, `<say>…</say>` (`ReplySay`). The text is read
/// by `ReplyMarkdownCache`, so SwiftUI drawing this again for an unrelated
/// update costs a lookup; and it is `Equatable`, applied with `.equatable()`, so
/// when the text has not changed SwiftUI does not even ask.
///
/// Nothing here animates: a reply's height changes with every token it grows by,
/// and the transcript's follow rule (`TranscriptViewKit`) reads exactly that.
///
/// While the reply is read aloud, the sentence being spoken is lit (natter#135):
/// `speaking` is its raw range, and only the row being spoken is given one, so
/// every other row still compares equal and is not drawn again when the
/// highlight moves. Lighting changes a colour and nothing else (`ReplyRendering.tint`),
/// so a row's height cannot change with it, and nothing here writes state or
/// reads geometry (issue #31).
struct AssistantReplyView: View, Equatable {
    let text: String
    /// The raw range of `text` being spoken, in UTF-16 units, or nil.
    var speaking: Range<Int>? = nil
    /// The reply has ended (`ChatTurn.isComplete`): a tag begun at its very end is
    /// shown, not held back (natter#269). A plain value, like `text`.
    var isComplete = false

    /// What is drawn: the cached reading of `text`, complete or still arriving.
    var rendering: ReplyRendering {
        ReplyMarkdownCache.shared.rendering(for: text, isComplete: isComplete)
    }

    var body: some View {
        let rendering = rendering
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rendering.segments.enumerated()), id: \.offset) { index, segment in
                switch segment {
                case .text(let attributed):
                    Text(rendering.text(attributed, segment: index, speaking: speaking))
                case .code(let code):
                    CodeBox(code: code, isLit: rendering.isLit(segment: index, speaking: speaking))
                case .rule:
                    Divider()
                }
            }
        }
    }
}

/// A fenced block: monospaced on a faint plate. Long lines wrap rather than
/// scroll: a scroll view of its own inside the transcript's might take the scroll
/// gestures the follow and unpin rules read, and was not tried.
///
/// While narration about it is spoken, the plate takes the read-along tint
/// (natter#135): the whole block, since narration is about the block.
private struct CodeBox: View {
    let code: String
    let isLit: Bool

    var body: some View {
        Text(verbatim: code)
            .font(.system(.callout, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isLit ? ReplyRendering.tint : Color.primary.opacity(0.08)))
    }
}
