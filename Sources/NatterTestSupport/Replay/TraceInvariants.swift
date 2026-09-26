import Foundation
import NatterTrace

/// Rules that hold for every session, whatever it contained — checked over the
/// recorded events of every replay, and (Phase 8) over field traces.
///
/// The verification design homes these in `NatterTrace.TraceInvariants`
/// (§1.8, §2.4) and shapes them over typed events. They live here for now
/// because the lines they read are still `.raw` prose: putting a prose parser
/// in NatterTrace would make the recorder parse its own output, which is the
/// opposite of the direction that module is going. Each rule moves there as its
/// log family becomes a typed kind, and the goldens say when that happened.
public enum TraceInvariants {
    public struct Violation: Sendable, Equatable, CustomStringConvertible {
        /// Stamp of the line that broke the rule; nil when the rule is about
        /// something that never happened (an unterminated playback).
        public let t: TimeInterval?
        public let rule: String
        public let detail: String

        public init(t: TimeInterval?, rule: String, detail: String) {
            self.t = t
            self.rule = rule
            self.detail = detail
        }

        public var description: String {
            let stamp = t.map { String(format: "%8.2f", $0) } ?? "     n/a"
            return "\(stamp) [\(rule)] \(detail)"
        }
    }

    /// One recorder line with its stamp — what every rule works on.
    struct Line {
        let t: TimeInterval
        let text: String
    }

    static func lines(_ events: [RecordedEvent]) -> [Line] {
        events.compactMap { event in
            guard case .raw(let text) = event.kind else { return nil }
            return Line(t: event.t, text: text)
        }
    }

    /// Every rule, over one session.
    public static func check(_ events: [RecordedEvent]) -> [Violation] {
        let lines = lines(events)
        return sendHasACause(lines) + noThinkCueAfterTurnDone(lines) + playStartEndAlternate(lines)
            + everyAskResolvedOnce(lines)
    }

    /// A `SEND` is always caused by something, and the cause is in the trace:
    /// the endpoint arbiter firing, a gated close flushing, the space bar, or
    /// typed text. An uncaused send is the failure mode the endpointing block
    /// exists to prevent — words leaving for the agent that the user did not
    /// finish saying.
    ///
    /// `CONTINUE` counts as a cause: a continuation puts the reclaimed segments
    /// back and the merged utterance is re-sent from the same code path, which
    /// in the gated modes is the close-flush it already logged.
    static func sendHasACause(_ lines: [Line]) -> [Violation] {
        let causes = ["endpoint fire", "gated flush", "key  forceSend", "text ", "CONTINUE"]
        var violations: [Violation] = []
        var causeSeen = false
        for line in lines {
            if causes.contains(where: { line.text.hasPrefix($0) }) { causeSeen = true }
            guard line.text.hasPrefix("SEND") else { continue }
            if !causeSeen {
                violations.append(Violation(
                    t: line.t, rule: "send-has-a-cause",
                    detail: "no endpoint fire / gated flush / forceSend / typed text precedes \(line.text)"))
            }
            causeSeen = false        // each send consumes its cause
        }
        return violations
    }

    /// The thinking ladder says "still working". Once the turn is done there is
    /// nothing to wait for, so a ping after `clde turnDone` and before the next
    /// `SEND` would be telling the user to keep waiting on an answer that has
    /// already arrived (natter#54's inverse, and what `verify-thinking.sh`
    /// checked by awk over stamps).
    ///
    /// `think cue cut` / `think cue clear` are exempt: both are fired by
    /// `spokenStart`, and reply audio legitimately starts after `turnDone` —
    /// cutting a cue there is the rule being enforced, not broken.
    static func noThinkCueAfterTurnDone(_ lines: [Line]) -> [Violation] {
        var violations: [Violation] = []
        var turnDone = false
        for line in lines {
            if line.text.hasPrefix("clde turnDone") { turnDone = true }
            if line.text.hasPrefix("SEND") { turnDone = false }
            guard turnDone, line.text.hasPrefix("think cue "),
                  !line.text.hasPrefix("think cue cut"),
                  !line.text.hasPrefix("think cue clear") else { continue }
            violations.append(Violation(
                t: line.t, rule: "no-think-cue-after-turn-done",
                detail: "\(line.text) — the turn was already done"))
        }
        return violations
    }

    /// Playback is a pair: every `play start` is followed by a `play end`, and
    /// nothing starts while something is playing. The engine's `speaking` flag,
    /// the mute tail and `turnAudioFinishedCount` all derive from this pair, so
    /// a missing end is a stuck `speaking` and a mic that never reopens.
    ///
    /// A trailing unterminated start is a violation too, and a real one:
    /// `docs/traces/2026-08-26-round14-quit-during-active-session.log` ends
    /// exactly that way — quit during playback — which is why the round-14
    /// replay is pinned to the violation it reports rather than to silence.
    static func playStartEndAlternate(_ lines: [Line]) -> [Violation] {
        var violations: [Violation] = []
        var playing: TimeInterval?
        for line in lines {
            if line.text.hasPrefix("play start") {
                if let open = playing {
                    violations.append(Violation(
                        t: line.t, rule: "play-start-end-alternate",
                        detail: "play start while the sentence from \(String(format: "%.2f", open)) is still playing"))
                }
                playing = line.t
            } else if line.text.hasPrefix("play end") {
                if playing == nil {
                    violations.append(Violation(
                        t: line.t, rule: "play-start-end-alternate",
                        detail: "play end with nothing playing"))
                }
                playing = nil
            }
        }
        if let open = playing {
            violations.append(Violation(
                t: open, rule: "play-start-end-alternate",
                detail: "play start at \(String(format: "%.2f", open)) never ended"))
        }
        return violations
    }

    /// Every approval the agent asks for is answered exactly once, and nothing is
    /// answered that was never asked (natter#182; security checklist question 5,
    /// which cited this rule before it existed).
    ///
    /// An ask opens with `perm ASK <tool> [id8] …` and is closed by exactly one of:
    /// - `perm auto-allow <tool>`: a standing rule, logged straight after its ask;
    /// - `perm allowOnce|allowAlways|deny <tool> via=<source>`: a person's answer;
    /// - `perm cancelled [id8]`: the agent withdrew it;
    /// - `perm deny-all (<reason>) n=N`: every ask still open, and N must be that
    ///   count. At teardown this is the refusal natter#181 made visible: before it,
    ///   the line was dropped, and this rule could not have been written honestly.
    ///
    /// The answer lines name the tool, not the id (they are the queue's lines, and
    /// the probes read them as they are), so a person's answer closes the OLDEST
    /// open ask for that tool, and an auto-allow the newest. The counts per tool
    /// are exact either way; which of two parked asks for the same tool an answer
    /// closed is not something this rule can tell.
    ///
    /// Violations: an ask still open when the trace ends; an answer or auto-allow
    /// with no open ask for its tool (a decision nobody was asked for, the shape of
    /// natter#81); a deny-all whose count disagrees with the asks open; an id asked
    /// again while still open. A `perm cancelled` for an ask already closed is not
    /// one: the agent may withdraw an ask it was just refused, and answering a
    /// withdrawn id is a no-op on its side.
    static func everyAskResolvedOnce(_ lines: [Line]) -> [Violation] {
        struct Open {
            let id: String
            let tool: String
            let t: TimeInterval
        }
        let rule = "every-ask-resolved-once"
        let answers: Set<Substring> = ["allowOnce", "allowAlways", "deny"]
        var open: [Open] = []
        var violations: [Violation] = []

        for line in lines where line.text.hasPrefix("perm ") {
            let words = line.text.split(separator: " ")
            if words.count >= 4, words[1] == "ASK", let id = bracketed(words[3]) {
                if open.contains(where: { $0.id == id }) {
                    violations.append(Violation(
                        t: line.t, rule: rule, detail: "[\(id)] asked again while still open"))
                }
                open.append(Open(id: id, tool: String(words[2]), t: line.t))
            } else if words.count == 3, words[1] == "auto-allow" {
                if let index = open.lastIndex(where: { $0.tool == words[2] }) {
                    open.remove(at: index)
                } else {
                    violations.append(Violation(
                        t: line.t, rule: rule, detail: "\(line.text): no open ask for \(words[2])"))
                }
            } else if words.count == 4, answers.contains(words[1]), words[3].hasPrefix("via=") {
                if let index = open.firstIndex(where: { $0.tool == words[2] }) {
                    open.remove(at: index)
                } else {
                    violations.append(Violation(
                        t: line.t, rule: rule, detail: "\(line.text): no open ask for \(words[2])"))
                }
            } else if words.count == 3, words[1] == "cancelled", let id = bracketed(words[2]) {
                open.removeAll { $0.id == id }
            } else if words.count >= 3, words[1] == "deny-all",
                      let count = words.last.flatMap({ $0.hasPrefix("n=") ? Int($0.dropFirst(2)) : nil }) {
                if count != open.count {
                    violations.append(Violation(
                        t: line.t, rule: rule,
                        detail: "\(line.text): \(open.count) ask(s) were open"))
                }
                open.removeAll()
            }
        }
        for ask in open {
            violations.append(Violation(
                t: ask.t, rule: rule,
                detail: "perm ASK \(ask.tool) [\(ask.id)] was never answered"))
        }
        return violations
    }

    /// `[abc12345]` → `abc12345`.
    private static func bracketed(_ word: Substring) -> String? {
        guard word.first == "[", word.last == "]", word.count > 2 else { return nil }
        return String(word.dropFirst().dropLast())
    }
}
