import Foundation
import NatterHostProtocol
import NatterProtocol
import Testing

/// The transcript patch rules (`ViewFrameComposer`, ADR 0015). The property that
/// matters is the last one: however many states are skipped between two frames
/// that are actually written, applying the patches in order reproduces the
/// newest transcript exactly — which is what lets the host's writer drop views.
struct ViewFrameComposerTests {
    static func turn(_ n: Int, _ role: ChatTurn.Role = .user, _ text: String? = nil, complete: Bool = true) -> ChatTurn {
        ChatTurn(
            id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!,
            role: role, text: text ?? "row \(n)", isComplete: complete)
    }

    static func frame(engineGen: UInt64 = 1, seq: UInt64 = 1) -> ViewFrame {
        ViewFrame(
            engineGen: engineGen, seq: seq, emittedAt: Date(timeIntervalSince1970: 0),
            status: .listening, partialText: "", micOpen: true, micMode: .open, bargeIn: .full,
            activeModel: nil, claudeSessionID: nil, approvals: [], transcript: nil)
    }

    /// What a frontend does with a patch: keep `from` rows, append `rows`.
    static func apply(_ patch: TranscriptPatch?, to mirror: [ChatTurn]) -> [ChatTurn] {
        guard let patch else { return mirror }
        precondition(patch.from <= mirror.count, "patch has no base")
        return Array(mirror[..<patch.from]) + patch.rows
    }

    @Test("the first frame carries the whole transcript from row 0")
    func firstFrameIsWhole() {
        var composer = ViewFrameComposer()
        let rows = [Self.turn(1), Self.turn(2, .assistant)]
        #expect(composer.compose(Self.frame(), transcript: rows).transcript == TranscriptPatch(from: 0, rows: rows))
    }

    @Test("an empty first transcript is still sent, so the frontend clears what it had")
    func emptyFirstTranscriptIsSent() {
        var composer = ViewFrameComposer()
        #expect(composer.compose(Self.frame(), transcript: []).transcript == TranscriptPatch(from: 0, rows: []))
    }

    @Test("an unchanged transcript sends no patch")
    func unchangedSendsNothing() {
        var composer = ViewFrameComposer()
        let rows = [Self.turn(1), Self.turn(2, .assistant)]
        _ = composer.compose(Self.frame(seq: 1), transcript: rows)
        #expect(composer.compose(Self.frame(seq: 2), transcript: rows).transcript == nil)
    }

    @Test("a growing reply replaces only its own row")
    func growingReplyIsOneRow() {
        var composer = ViewFrameComposer()
        _ = composer.compose(Self.frame(), transcript: [Self.turn(1), Self.turn(2, .assistant, "Thr", complete: false)])
        let grown = Self.turn(2, .assistant, "Three files.", complete: false)
        #expect(composer.compose(Self.frame(), transcript: [Self.turn(1), grown]).transcript
            == TranscriptPatch(from: 1, rows: [grown]))
    }

    @Test("an appended row is sent alone")
    func appendedRowAlone() {
        var composer = ViewFrameComposer()
        _ = composer.compose(Self.frame(), transcript: [Self.turn(1)])
        #expect(composer.compose(Self.frame(), transcript: [Self.turn(1), Self.turn(2)]).transcript
            == TranscriptPatch(from: 1, rows: [Self.turn(2)]))
    }

    @Test("a withdrawn exchange shortens the transcript to where it began")
    func withdrawalTruncates() {
        var composer = ViewFrameComposer()
        _ = composer.compose(Self.frame(), transcript: [Self.turn(1), Self.turn(2), Self.turn(3, .assistant)])
        #expect(composer.compose(Self.frame(), transcript: [Self.turn(1)]).transcript
            == TranscriptPatch(from: 1, rows: []))
    }

    @Test("a frame from a new engine starts again from row 0, because row identity is per engine")
    func newEngineStartsOver() {
        var composer = ViewFrameComposer()
        let rows = [Self.turn(1), Self.turn(2)]
        _ = composer.compose(Self.frame(engineGen: 1), transcript: rows)
        #expect(composer.compose(Self.frame(engineGen: 2), transcript: rows).transcript
            == TranscriptPatch(from: 0, rows: rows))
    }

    @Test("a resync starts again from row 0 even when nothing changed")
    func resyncStartsOver() {
        var composer = ViewFrameComposer()
        let rows = [Self.turn(1), Self.turn(2)]
        _ = composer.compose(Self.frame(), transcript: rows)
        composer.requestResync()
        #expect(composer.compose(Self.frame(), transcript: rows).transcript == TranscriptPatch(from: 0, rows: rows))
    }

    @Test("patches applied in order reproduce the newest transcript however many states were skipped")
    func skippedStatesStillConverge() {
        // A conversation's life: user row, a reply streaming in, a tool notice
        // splitting it, a second bubble, a continuation withdrawing the
        // exchange, a new exchange. Every subset of it that keeps the order is
        // a way the writer could have coalesced it.
        let states: [[ChatTurn]] = [
            [],
            [Self.turn(1)],
            [Self.turn(1), Self.turn(2, .assistant, "Le", complete: false)],
            [Self.turn(1), Self.turn(2, .assistant, "Let me look.", complete: false)],
            [Self.turn(1), Self.turn(2, .assistant, "Let me look."), Self.turn(3, .notice, "[Bash…]")],
            [Self.turn(1), Self.turn(2, .assistant, "Let me look."), Self.turn(3, .notice, "[Bash…]"),
             Self.turn(4, .assistant, "Three", complete: false)],
            [Self.turn(1)],
            [Self.turn(1), Self.turn(5)],
            [Self.turn(1), Self.turn(5), Self.turn(6, .assistant, "Sure.")],
        ]
        for mask in 1..<(1 << states.count) {
            let written = states.indices.filter { mask & (1 << $0) != 0 }.map { states[$0] }
            var composer = ViewFrameComposer()
            var mirror: [ChatTurn] = [Self.turn(99, .notice, "stale")]
            for transcript in written {
                mirror = Self.apply(composer.compose(Self.frame(), transcript: transcript).transcript, to: mirror)
                #expect(mirror == transcript, "mask \(mask)")
            }
        }
    }
}
