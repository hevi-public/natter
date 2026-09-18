import Foundation
import NatterTrace

/// The decisions a session made, in order, with the stamp each was made at —
/// the thing a replay golden pins (plan §3 PR 3.1, §2 "Replay goldens").
///
/// A flight recorder holds everything: inputs (`stt vol`, `text hi`, `key
/// micPress`), the agent's half of the conversation (`clde ready`, `clde
/// blockDone`), diagnostics (`tick alive`, `app ui rescue`) and decisions. Only
/// the last group belongs in a golden: the others are either what the script
/// already says, or noise that would make the golden churn for reasons that are
/// not behaviour changes.
///
/// ## The vocabulary, and why each line is in it
///
/// Everything the endpointing/calibration/dedup/continuation/gated-flush block
/// decides — which is precisely the code PRs 3.2, 3.3 and 3.5 move:
///
/// - `endpoint hold [...]` / `endpoint fire [...]` — the arbiter's output. Holds
///   are included deliberately: they ARE the decision most of the time (the
///   engine is deciding, every tick, not to send), and dropping them would let
///   a move change when the hold starts or stops without a diff. They are
///   already rate-limited to one per 2 s in the engine, and consecutive
///   byte-identical holds are collapsed here so a stalled state cannot bloat a
///   golden.
/// - `SEND`, `CONTINUE`, `BARGE-IN`, `gated flush [...]`, `PROMOTE volatile`,
///   `gated tail duplicate dropped`, `backchannel ignored` — the utterance
///   lifecycle.
/// - `CALIBRATE ...` — the energy threshold's derivation.
/// - `mic OPEN` / `mic CLOSED` / `mic MUTED` / `mic unmuted` / `mic mode` — the
///   gate, whose single-writer rule PR 3.5 moves into `MicGatePolicy`.
/// - `think cue ...` / `perm ...` — the two cue ladders and the approval path.
///   Beyond the plan's list, which names only `think cue N` and `perm hold cue
///   N`: an approval golden that showed the hold pings but neither the ask nor
///   the answer would pin nothing about the path they belong to, and every
///   `perm` line is a decision (`perm ASK` is logged when the ask is accepted,
///   not when it is received — an auto-allowed one says `perm auto-allow`
///   instead).
/// - `play start` / `play end` — the speech boundary the whole barge-in and
///   continuation logic keys on (`turnAudioFinishedCount`).
/// - `interrupt ack consumed` — the swallow that PR 2.2 deliberately left in
///   the engine.
///
/// Deliberately NOT in it: `tick alive` (a heartbeat — its numbers move with
/// every unrelated change), `stt vol`/`stt FINAL`/`text`/`key` (inputs: the
/// script is their golden), `clde *` (the agent's half, also an input),
/// `app *` (the view model's diagnostics), `EVENT LOOP STALL` / `tick consumer
/// lag` (wall-clock facts a `ManualClock` cannot produce), and the
/// `=== engine start/stop` pair (typed kinds, not decisions).
public enum DecisionTrace {
    /// One decision: the stamp and the recorder line, verbatim.
    public struct Entry: Sendable, Equatable {
        public let t: TimeInterval
        public let line: String

        public init(t: TimeInterval, line: String) {
            self.t = t
            self.line = line
        }

        /// `"%8.2f <line>"` — the flight recorder's own column layout, so a
        /// golden and a field trace can be diffed against each other
        /// (`scripts/diff-decisions.sh`).
        public var rendered: String {
            "\(String(format: "%8.2f", t)) \(line)"
        }
    }

    /// The line prefixes that count as decisions. Kept as data, in one place:
    /// `scripts/diff-decisions.sh` carries the same list for field traces, and
    /// the two are checked against each other by a test.
    public static let vocabulary: [String] = [
        "BARGE-IN",
        "CALIBRATE",
        "CONTINUE",
        "PROMOTE volatile",
        "SEND",
        "backchannel ignored",
        "endpoint fire",
        "endpoint hold",
        "gated flush",
        "gated tail duplicate dropped",
        "interrupt ack consumed",
        "mic CLOSED",
        "mic MUTED",
        "mic OPEN",
        "mic mode",
        "mic unmuted",
        "perm ",
        "play end",
        "play start",
        "think cue ",
    ]

    /// Is this recorder line a decision?
    public static func isDecision(_ line: String) -> Bool {
        vocabulary.contains { line.hasPrefix($0) }
    }

    /// The decisions in a recorded session, in recording order.
    ///
    /// Reads `.raw` lines only. Typed kinds (`engine.start`, `engine.stop`) are
    /// lifecycle, not decisions; when a decision family becomes typed (plan
    /// §0.3b onwards) it gets a case here and the goldens change in that PR,
    /// which is the point of them.
    public static func entries(from events: [RecordedEvent]) -> [Entry] {
        var entries: [Entry] = []
        for event in events {
            guard case .raw(let line) = event.kind, isDecision(line) else { continue }
            // Consecutive identical lines collapse. Only `endpoint hold` can
            // actually repeat byte-for-byte (its stamps are inside the line as
            // rounded idle times), and a golden should not grow because an
            // engine sat in the same state for longer.
            if entries.last?.line == line { continue }
            entries.append(Entry(t: event.t, line: line))
        }
        return entries
    }

    /// The golden file's content: one decision per line, newline-terminated.
    public static func render(_ entries: [Entry]) -> String {
        entries.map(\.rendered).joined(separator: "\n") + "\n"
    }

    public static func render(from events: [RecordedEvent]) -> String {
        render(entries(from: events))
    }
}
