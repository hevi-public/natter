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
    /// A canvas panel the agent got back from `show` or `show_file`
    /// (natter#205): the step drives that panel's template instead of the
    /// Workspace diff. A step with a panel names no `file` or `lines`.
    public let panel: PanelID?
    /// The panel template's own `step` payload — `{"lines": "12-18"}` for a
    /// file, a node or a point for the d3 templates. A JSON object of at most
    /// `DisplayLimits.maxStepFocusBytes` encoded; nil with a panel is `{}`.
    public let focus: JSONValue?

    public init(
        say: String, file: String? = nil, lines: LineRange? = nil, panel: PanelID? = nil, focus: JSONValue? = nil
    ) {
        self.say = say
        self.file = file
        self.lines = lines
        self.panel = panel
        self.focus = focus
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
    ///
    /// natter#205: a step naming a canvas `panel` shows that panel's
    /// template `step(focus)` instead — the display action changes, its timing
    /// and the scheduler's rules do not.
    public func displayCommand(forStep index: Int) -> DisplayCommand? {
        guard steps.indices.contains(index) else { return nil }
        if let panel = steps[index].panel { return .step(panel: panel, focus: steps[index].focus ?? .object([:])) }
        guard let path = steps[index].file ?? file else { return nil }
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
            if let problem = Self.panelProblem(step, number: number) { return problem }
            if step.lines != nil, step.file == nil, file == nil {
                return .init("""
                    step \(number) gives `lines` but no `file`, and there is no top-level \
                    `file` to use.
                    """)
            }
        }
        return nil
    }

    /// natter#205's rules for a step's `panel` and `focus`: a panel from the
    /// canvas alphabet that is not the Workspace diff, never beside a `file`
    /// or `lines` of the step's own, and a focus that is a small object and
    /// only with a panel.
    private static func panelProblem(_ step: PresentationStep, number: Int) -> PresentationScriptError? {
        if let focus = step.focus {
            guard step.panel != nil else { return .init("step \(number) gives `focus` but no `panel`.") }
            guard case .object = focus else { return .init("step \(number)'s `focus` must be a JSON object.") }
            guard let bytes = try? focus.encodedByteCount(), bytes <= DisplayLimits.maxStepFocusBytes else {
                return .init("""
                    step \(number)'s `focus` is over \(DisplayLimits.maxStepFocusBytes) bytes encoded; it \
                    names what to highlight, never content.
                    """)
            }
        }
        guard let panel = step.panel else { return nil }
        if panel == .changes {
            return .init("step \(number)'s `panel` cannot be \"changes\": show the workspace diff with `file` and `lines`.")
        }
        if !panel.isCanvasPanel {
            return .init("step \(number)'s `panel` must be a panel name you got back from show or show_file.")
        }
        if step.file != nil || step.lines != nil {
            return .init("""
                step \(number) gives both `panel` and `file` or `lines`: a panel step highlights through \
                its `focus`, a diff step through `file` and `lines`.
                """)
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
            let panel: PanelID?
            switch object["panel"] {
            case nil, is NSNull: panel = nil
            case let value as String: panel = PanelID(rawValue: value)
            default: return .failure(.init("step \(number)'s `panel` must be a panel name string."))
            }
            let focus: JSONValue?
            switch object["focus"] {
            case nil, is NSNull: focus = nil
            case let value:
                guard let parsed = JSONValue(foundation: value) else {
                    return .failure(.init("step \(number)'s `focus` must be a JSON object."))
                }
                focus = parsed
            }
            steps.append(PresentationStep(
                say: say.trimmingCharacters(in: .whitespacesAndNewlines),
                file: stepFile, lines: lines, panel: panel, focus: focus))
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
