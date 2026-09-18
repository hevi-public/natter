import Foundation

/// The engine's flight recorder: stamps a kind with `t = at - epoch` and
/// hands the event to every sink. One per engine run, opened where the old
/// debug log was opened and closed where its handle was closed. Holds no
/// clock of its own — the caller passes `at`, so a `ManualClock` makes stamps
/// exact in tests and the engine keeps its own notion of "now".
public final class FlightRecorder: Sendable {
    public let epoch: Date
    private let sinks: [any TraceSink]

    public init(epoch: Date, sinks: [any TraceSink]) {
        self.epoch = epoch
        self.sinks = sinks
    }

    /// Records and returns the event (the return is for tests and callers
    /// that want the stamp; ignoring it is the common case).
    @discardableResult
    public func record(_ kind: EventKind, at: Date) -> RecordedEvent {
        let event = RecordedEvent(t: at.timeIntervalSince(epoch), at: at, kind: kind)
        for sink in sinks { sink.write(event) }
        return event
    }

    public func close() {
        for sink in sinks { sink.close() }
    }

    /// The legacy prose line for an event, newline included — the exact bytes
    /// `ChatEngine.log` wrote before PR 0.3 (verified against
    /// ChatEngine.swift:730–734 at commit 856405a, 2026-09-12):
    /// `String(format: "%8.2f", t)`, one space, the text, `\n`. Static so the
    /// formatter is unit-testable against `docs/traces/*.log` without a file.
    public static func legacyLine(for event: RecordedEvent) -> String {
        let stamp = String(format: "%8.2f", event.t)
        return "\(stamp) \(legacyText(for: event.kind))\n"
    }

    /// The text after the stamp column. Every typed kind renders itself here,
    /// pinned by a golden test per line; `.raw` is the line itself.
    static func legacyText(for kind: EventKind) -> String {
        switch kind {
        case .raw(let text):
            text
        case .engineStart(let capability, let tts, let aecRequested, let thinkCueScale):
            // Moved verbatim from ChatEngine.openDebugLog (commit c21ab94):
            // the scale suffix appears only when the seam is in use.
            "=== engine start capability=\(capability) tts=\(tts) aecRequested=\(aecRequested)"
                + (thinkCueScale == 1.0 ? "" : " thinkCueScale=\(String(format: "%.2f", thinkCueScale))")
        case .engineStop:
            "=== engine stop"
        case .audioConfigChanged:
            // The exact bytes `VoiceSession.logEvent` wrote for this event
            // until natter#49 made it a typed kind.
            "AUDIO CONFIG CHANGED (device/route switch)"
        case .audioRecoveryAttempt(let strategy, let attempt):
            "audio recovery attempt \(attempt) (\(strategy))"
        case .audioRecoveryAttemptFailed(let strategy, let attempt, let error):
            "audio recovery attempt \(attempt) (\(strategy)) FAILED: \(error)"
        case .audioRecovered(let strategy, let attempt, let inputRate):
            "audio RECOVERED by \(strategy) on attempt \(attempt) (rate=\(inputRate))"
        case .audioRecoveryFailed(let attempts):
            "audio recovery FAILED after \(attempts) attempts"
        case .audioPlaybackDropped(let replay):
            replay
                ? "audio playback DROPPED again on replay (sentence lost)"
                : "audio playback DROPPED (nothing rendered; replaying once)"
        case .audioReplayDisabled(let afterDrops):
            "audio replay DISABLED after \(afterDrops) sentences lost in a row"
                + " (drop detection is suspect; reporting only from here)"
        }
    }
}
