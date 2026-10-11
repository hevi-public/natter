import Foundation
import NatterProtocol
import NatterSpeech

/// What the bubble lights while a reply is read aloud (natter#135): a transcript
/// row and a raw range of its text, in UTF-16 units of `ChatTurn.text`. For
/// narration it is the block the narration is about (ADR 0021 decision 7), since
/// the `<say>` text itself is never shown.
///
/// Playback is this device's, so this never goes on the wire: it is a device
/// fact like `micOpen`, carried by `ClientViewState` and nothing else.
public struct SpeakingChunk: Sendable, Equatable {
    public let turnID: UUID
    public let range: Range<Int>

    public init(turnID: UUID, range: Range<Int>) {
        self.turnID = turnID
        self.range = range
    }
}

/// Which row and raw range every queued reply sentence came from, and which one
/// is being spoken (natter#135). Pure: `VoiceClient` owns one, calls it at the
/// points of the reply path and the pipeline's hooks named on each method, and
/// publishes `current`. Nothing here feeds a decision; it is read only for the
/// view.
///
/// When the highlight moves, and when it goes (the owner's ask on the issue,
/// 2026-09-17, and the design of 2026-10-09):
/// - a reply sentence that starts lights its chunk;
/// - speech that is not a reply sentence from the transcript (an approval
///   announcement, a `present` step) clears it, since the bubble would claim to
///   be the thing being said;
/// - a sentence that ends normally leaves it lit until the next one starts, so it
///   does not flicker off between sentences; it goes once the turn is over and
///   no reply sentence is still queued, because a highlight on a finished reply
///   asserts something false;
/// - a sentence that is cut off (barge-in, an interruption) leaves it where the
///   speech stopped, until the next send;
/// - every one of these acts only for the sentence lit last, by id, because the
///   end of an old sentence can arrive after a new one has started.
struct ReadAlong {
    private(set) var current: SpeakingChunk?
    private var currentID: SpeechID?
    /// The lit sentence finished playing on its own.
    private var currentEnded = false
    /// Reply sentences queued and not yet ended or dropped, with what each lights
    /// (nil: narration of nothing on screen, or no row to light).
    private var queued: [SpeechID: SpeakingChunk?] = [:]

    /// The row this content block's text is landing in, and how much of the block
    /// came before that row began: the filter counts offsets from the start of the
    /// block, and a row sealed mid-block (a notice; ADR 0021, "Offsets") would
    /// start counting from zero.
    private var row: (id: UUID, base: Int)?
    /// UTF-16 units of the block fed to the filter so far.
    private var fed = 0

    /// A reply delta, before it goes to the filter. `openRow` is the row the
    /// client's projection appended it to.
    mutating func delta(_ text: String, openRow: UUID?) {
        if openRow != row?.id { row = openRow.map { ($0, fed) } }
        fed += text.utf16.count
    }

    /// The filter starts over, at a block's end or on a discard: offsets count
    /// from zero again. Sentences already queued keep what they light.
    mutating func blockEnded() {
        row = nil
        fed = 0
    }

    /// A reply sentence handed to the pipeline under `id`.
    mutating func queue(_ sentence: SpokenSentence, id: SpeechID) {
        queued.updateValue(chunk(for: sentence), forKey: id)
    }

    /// `onSpokenStart`.
    mutating func started(_ id: SpeechID) {
        currentEnded = false
        if let lit = queued[id] {
            current = lit
            currentID = id
        } else {
            current = nil
            currentID = nil
        }
    }

    /// `onSpokenEnd`. `turnOver`: the agent is not working on a turn.
    mutating func ended(_ id: SpeechID, cancelled: Bool, turnOver: Bool) {
        queued[id] = nil
        guard id == currentID, !cancelled else { return }
        currentEnded = true
        clearIfReplyFinished(turnOver: turnOver)
    }

    /// `onSpeechDropped`: the sentence never played.
    mutating func dropped(_ id: SpeechID, turnOver: Bool) {
        queued[id] = nil
        clearIfReplyFinished(turnOver: turnOver)
    }

    /// The turn is over; the reply may still be playing.
    mutating func turnEnded() {
        clearIfReplyFinished(turnOver: true)
    }

    /// The user sent something: the highlight belonged to the reply before it.
    mutating func sent() {
        clear()
    }

    private mutating func clearIfReplyFinished(turnOver: Bool) {
        if currentEnded, turnOver, queued.isEmpty { clear() }
    }

    private mutating func clear() {
        current = nil
        currentID = nil
        currentEnded = false
    }

    /// What `sentence` lights, in its row's own offsets. A sentence that began
    /// before the row did (only possible across a mid-block seal) lights its part
    /// in this row.
    private func chunk(for sentence: SpokenSentence) -> SpeakingChunk? {
        guard let row else { return nil }
        let raw: Range<Int>?
        switch sentence.source {
        case .prose: raw = sentence.rawRange
        case .say(let narrates): raw = narrates
        }
        guard let raw, raw.upperBound > row.base else { return nil }
        return SpeakingChunk(turnID: row.id, range: max(raw.lowerBound - row.base, 0)..<(raw.upperBound - row.base))
    }
}
