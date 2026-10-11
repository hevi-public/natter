import SwiftUI

/// An assistant reply laid out from its Markdown (natter#188), without what it
/// holds for the ear alone, `<say>…</say>` (`ReplySay`). The text is read
/// by `ReplyMarkdownCache`, so SwiftUI drawing this again for an unrelated
/// update costs a lookup; and it is `Equatable`, applied with `.equatable()`, so
/// when the text has not changed SwiftUI does not even ask.
///
/// Nothing here animates: a reply's height changes with every token it grows by,
/// and the transcript's follow rule (`TranscriptViewKit`) reads exactly that.
struct AssistantReplyView: View, Equatable {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(ReplyMarkdownCache.shared.segments(for: text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let attributed):
                    Text(attributed)
                case .code(let code):
                    CodeBox(code: code)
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
private struct CodeBox: View {
    let code: String

    var body: some View {
        Text(verbatim: code)
            .font(.system(.callout, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}
