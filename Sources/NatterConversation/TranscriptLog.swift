import Foundation
import NatterProtocol

// TranscriptLog — moved verbatim from `SpeechChatCore/UIBridge.swift` (lines
// 120–167 at commit 0f4fa8b) in PR 5.3 (plan §1.1: "`TranscriptLog`
// (UIBridge.swift:130–166)" belongs to NatterConversation). Only the access
// level changed: the type and its four mutators are `public` so the engine,
// which still holds the state value and builds `UISnapshot` from it, can read
// `turns`/`revision`/`structureRevision`.
//
// It sits on the SERVER side because the transcript is the conversation's, not
// the view's: plan §1.3 has the client reducing its own copy from sequenced
// events and keeping the revision counters (H7) — the counters are what the
// snapshot coalescing is built on, and they move with the log rather than being
// reinvented on the client.

/// Transcript plus O(1) change tokens. Every mutation goes through these
/// methods; `turns` is private(set) so nothing else CAN change the content,
/// and the revisions therefore cannot silently fall behind it.
/// `revision` bumps on any change; `structureRevision` bumps only when turns
/// are added or removed.
///
// INV-H7: see docs/invariants/INV-H7-no-observer.md
/// NOTE deliberately NO `didSet` on `turns` and no property observer anywhere
/// here: an observer on the array would force a full COW copy on every
/// in-place `turns[i].text += delta` (~100x/s during a reply). (H7)
public struct TranscriptLog: Sendable {
    public private(set) var turns: [ChatTurn]
    public private(set) var revision: UInt64 = 0
    public private(set) var structureRevision: UInt64 = 0

    public init(restored: [ChatTurn]) { turns = restored }   // seed: revisions stay 0

    public mutating func append(_ turn: ChatTurn) {
        turns.append(turn)
        revision &+= 1
        structureRevision &+= 1
    }

    public mutating func remove(id: UUID) {
        let before = turns.count
        turns.removeAll { $0.id == id }
        guard turns.count != before else { return }   // no false bump
        revision &+= 1
        structureRevision &+= 1
    }

    public mutating func appendText(_ text: String, to id: UUID) {
        guard !text.isEmpty, let i = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[i].text += text
        revision &+= 1
    }

    /// Idempotent: a second markComplete on the same turn must not bump the
    /// revision (stopInternal and bargeIn both call it possibly after
    /// claudeTurnDone already did) — a false bump would make the VM reassign
    /// an equal transcript and re-fire AppModel's store sink.
    public mutating func markComplete(id: UUID) {
        guard let i = turns.firstIndex(where: { $0.id == id }), !turns[i].isComplete else { return }
        turns[i].isComplete = true
        revision &+= 1
    }
}
