import Foundation
import NatterProtocol

// MARK: - the `present` tool's script (ADR 0018 decision 6, natter#204)
//
// What one `present` call asks for, as a typed value: parsed from the MCP
// arguments on the helper side (`DisplayMCPServer`), sent over the display
// socket, and validated again by `PresentationScheduler` on the app side
// before anything is spoken. The agent writes every field of it, so nothing
// here is trusted beyond its shape.

/// The limits on one presentation. Each is a number the agent cannot
/// negotiate: it is told them in the tool's schema and description, and a
/// call over them gets an `isError` result explaining which one.
public enum PresentationLimits {
    /// At most this many steps per call. A longer walkthrough is several
    /// presentations: each call blocks the agent's turn until it finishes,
    /// and a shorter call returns sooner with what was actually heard.
    public static let maxSteps = 8
    /// Characters of `say` per step — one or two short spoken sentences.
    public static let maxSayCharacters = 240
    /// natter's own wall-clock cap on a presentation. A call that takes
    /// 90 s or 150 s completed normally against CLI 2.1.274, whose tool
    /// timeouts' defaults are unknown but above 150 s (probed 2026-09-28 with
    /// a stub MCP server). 120 s keeps a presentation under the longest
    /// duration verified to work, so the agent gets natter's "(timed out)"
    /// result rather than the CLI's.
    public static let wallClockCap: TimeInterval = 120
    /// The helper's socket read timeout for a `present` call. Above the cap,
    /// so the app's own timed-out result always arrives first; it only fires
    /// when the app itself has stopped answering.
    public static let helperSocketTimeout: TimeInterval = 180
}

/// One step: a line to speak, and optionally what to show while it is spoken.
public struct PresentationStep: Codable, Sendable, Equatable {
    /// Spoken as one utterance, whole (no sentence chunking), trimmed.
    public let say: String
    /// Relative to the workspace; nil falls back to the script's `file`.
    public let file: String?
    /// New-file line numbers to highlight.
    public let lines: LineRange?

    public init(say: String, file: String? = nil, lines: LineRange? = nil) {
        self.say = say
        self.file = file
        self.lines = lines
    }
}

/// A whole `present` call: the default file and the steps.
public struct PresentationScript: Codable, Sendable, Equatable {
    /// The file a step shows when it names no `file` of its own.
    public let file: String?
    public let steps: [PresentationStep]

    public init(file: String? = nil, steps: [PresentationStep]) {
        self.file = file
        self.steps = steps
    }

    /// What a step shows when its audio starts, or nil for a step with no
    /// file to show.
    ///
    /// A step's effective file is its own `file`, or else the script's; a step
    /// with an effective file shows it, with its `lines` highlighted if it
    /// gives any (decided 2026-09-28 in natter#204's QA, replacing the first
    /// build's "only a step naming its own file or lines shows anything", so
    /// that `{file: X, steps: [{say: …}]}` shows X on step 1). A step with no
    /// effective file shows nothing; validation has already refused `lines`
    /// with no file anywhere. Whether the command actually fires is the
    /// scheduler's call: it skips one that repeats the previous step's.
    public func displayCommand(forStep index: Int) -> DisplayCommand? {
        guard steps.indices.contains(index), let path = steps[index].file ?? file else { return nil }
        return .showDiff(path: path, lines: steps[index].lines)
    }

    /// The first thing wrong with this script, or nil when it is within every
    /// limit. Checked on both sides of the socket: the helper checks the MCP
    /// arguments with `parse(arguments:)`, and the scheduler checks the value
    /// it receives, so a request that did not come through the helper is
    /// held to the same rules.
    public var validationError: PresentationScriptError? {
        if let file, file.isEmpty { return .init("`file` must be a non-empty path.") }
        if steps.isEmpty { return .init("present needs at least one step.") }
        if steps.count > PresentationLimits.maxSteps {
            return .init("""
                present takes at most \(PresentationLimits.maxSteps) steps; this call had \
                \(steps.count). Split the walkthrough into shorter presentations.
                """)
        }
        for (index, step) in steps.enumerated() {
            let number = index + 1
            let say = step.say.trimmingCharacters(in: .whitespacesAndNewlines)
            if say.isEmpty {
                return .init("step \(number)'s `say` is empty: every step is spoken.")
            }
            if say.count > PresentationLimits.maxSayCharacters {
                return .init("""
                    step \(number)'s `say` is \(say.count) characters; the limit is \
                    \(PresentationLimits.maxSayCharacters). Keep each step to one or two short \
                    sentences.
                    """)
            }
            if let stepFile = step.file, stepFile.isEmpty {
                return .init("step \(number)'s `file` must be a non-empty path.")
            }
            if step.lines != nil, step.file == nil, file == nil {
                return .init("""
                    step \(number) gives `lines` but no `file`, and there is no top-level \
                    `file` to use.
                    """)
            }
        }
        return nil
    }

    /// The MCP `tools/call` arguments to a script, or the message the agent
    /// gets back as an `isError` result. Strict on shape — a step must be an
    /// object with a `say` string, `lines` must be `"12"` or `"12-18"` — and
    /// then held to `validationError`'s limits.
    ///
    /// The bare-string form (`"steps": ["draft", "review"]`) is refused with
    /// its own message: it is what a model produced against a stub schema
    /// that allowed it (the 2026-09-28 interrupt probe), and v1 has no
    /// display-only or say-less steps to map it onto.
    public static func parse(arguments: [String: Any]) -> Result<PresentationScript, PresentationScriptError> {
        let file: String?
        switch arguments["file"] {
        case nil, is NSNull: file = nil
        case let value as String: file = value
        default: return .failure(.init("`file` must be a path string."))
        }
        guard let rawSteps = arguments["steps"] as? [Any] else {
            return .failure(.init("""
                present needs `steps`: an array of 1 to \(PresentationLimits.maxSteps) objects, \
                each with a `say` string.
                """))
        }
        var steps: [PresentationStep] = []
        for (index, raw) in rawSteps.enumerated() {
            let number = index + 1
            guard let object = raw as? [String: Any] else {
                if raw is String {
                    return .failure(.init("""
                        step \(number) must be an object like {"say": "…"}, not a bare string.
                        """))
                }
                return .failure(.init("step \(number) must be an object with a `say` string."))
            }
            guard let say = object["say"] as? String else {
                return .failure(.init("""
                    step \(number) needs a `say` string: every step is spoken, there are no \
                    silent steps.
                    """))
            }
            let stepFile: String?
            switch object["file"] {
            case nil, is NSNull: stepFile = nil
            case let value as String: stepFile = value
            default: return .failure(.init("step \(number)'s `file` must be a path string."))
            }
            let lines: LineRange?
            switch object["lines"] {
            case nil, is NSNull:
                lines = nil
            case let value as String:
                guard let parsed = LineRange(parsing: value) else {
                    return .failure(.init(linesMessage(step: number)))
                }
                lines = parsed
            default:
                return .failure(.init(linesMessage(step: number)))
            }
            steps.append(PresentationStep(
                say: say.trimmingCharacters(in: .whitespacesAndNewlines),
                file: stepFile, lines: lines))
        }
        let script = PresentationScript(file: file, steps: steps)
        if let problem = script.validationError { return .failure(problem) }
        return .success(script)
    }

    private static func linesMessage(step: Int) -> String {
        """
        step \(step)'s `lines` must be a string like "12" or "12-18": 1-based new-file line \
        numbers, the first no greater than the last.
        """
    }
}

/// Why a `present` call was refused before anything was spoken. The message
/// goes back to the agent verbatim as the tool's `isError` result.
public struct PresentationScriptError: Error, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}
