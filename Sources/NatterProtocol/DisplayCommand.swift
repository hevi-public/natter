import Foundation

// MARK: - the agent-driven display channel (ADR 0018, natter#202 phase A)
//
// The wire vocabulary for "the agent shows something while it talks", carried
// separately from every tool-approval type in this file's neighbourhood: the
// display tools never reach `can_use_tool` (ADR 0018 decision 5), so nothing
// here composes with `PermissionAsk`/`ApprovalRequest`. What IS shared with
// them is the module: both a server module (`NatterServer`, wiring the
// command into the conversation — phase B) and the standalone MCP process
// (`NatterDisplay`) need the same command and result shapes, so they live
// here rather than in either.

/// The name every client and every launch flag calls the display MCP server
/// by — `mcp__natter-display__show_diff` is what the model sees the tool as
/// (ADR 0018 decision 1, `--mcp-config`'s `mcpServers` key). One constant so
/// `NatterAgent` (the launch flags) and `NatterDisplay` (the server it
/// launches) name it identically without either importing the other —
/// `NatterAgent` cannot depend on `NatterDisplay` (see that module's README),
/// and `NatterProtocol` is the one leaf both already reach.
public enum DisplayMCP {
    public static let serverName = "natter-display"

    /// The one tool this phase serves. The model calls it as
    /// `mcp__natter-display__show_diff` — verified against CLI 2.1.274,
    /// 2026-09-28, by driving a stub MCP server through
    /// `--mcp-config`/`--allowedTools` and capturing both sides of the
    /// wire (`Tests/NatterDisplayTests/Fixtures/`, `Tests/NatterAgentTests/
    /// Fixtures/stream-json/` for the CLI's own stream-json side —
    /// `ClaudeCLIHarnessParseTests.mcpToolUseParsesAsOrdinaryToolActivity`
    /// pins the second half).
    public static let showDiffToolName = "show_diff"

    /// Narration and display together (ADR 0018 decision 6, natter#204): the
    /// model calls it as `mcp__natter-display__present`. Each step is spoken
    /// while its lines are highlighted, and the call returns when the
    /// narration ends.
    public static let presentToolName = "present"

    /// One generic tool for the canvas (ADR 0019 item 6, natter#206 phase B,
    /// decided 2026-10-03): `show(template, data, panel?, title?)`. The model
    /// calls it as `mcp__natter-display__show`; each `CanvasTemplateName` is a
    /// template it may name.
    public static let showToolName = "show"

    /// A workspace file, read by natter under the conversation's read rules,
    /// in a canvas panel through the `code` template (natter#205, ADR 0018
    /// item 8). The model calls it as `mcp__natter-display__show_file`.
    public static let showFileToolName = "show_file"

    /// The name the model sees a tool of this server as — `mcp__<server>__<tool>`,
    /// the form the CLI's own stream-json reports it in (verified 2026-09-28,
    /// CLI 2.1.274; `ClaudeCLIHarnessParseTests.mcpToolUseParsesAsOrdinaryToolActivity`).
    /// The system prompt names the tools this way because they are deferred
    /// behind ToolSearch until first use.
    public static func qualifiedName(_ tool: String) -> String {
        "mcp__\(serverName)__\(tool)"
    }

    /// The name a harness's model is told a tool of this server by (ADR 0023).
    /// Copilot's is `<server>-<tool>`: the title its `tool_call` carried for
    /// the display stub's `show_diff` was `natter-display-show_diff` (captured
    /// from CLI 1.0.119 on 2026-12-02, `mcp-ask.jsonl` in NatterAgentTests).
    /// That the model is shown the tool under that same spelling is a
    /// hypothesis: the capture's model found the tool from "the natter-display
    /// show_diff tool", and was never given this form.
    public static func qualifiedName(_ tool: String, for harness: HarnessKind) -> String {
        switch harness {
        case .claudeCLI: return qualifiedName(tool)
        case .copilotCLI: return "\(serverName)-\(tool)"
        }
    }
}

/// A 1-based, inclusive range of NEW-file line numbers — the lines a
/// presentation step highlights in the workspace diff (natter#204). "New
/// file" because that is the side of a diff the working tree has: an added
/// or context row carries one, a removed row does not.
///
/// Only a valid range can exist: `start >= 1` and `start <= end`, checked by
/// both initialisers and by decoding, so a hand-built or hostile socket
/// payload cannot carry `0` or a reversed range past the codec.
public struct LineRange: Codable, Sendable, Hashable, CustomStringConvertible {
    public let start: Int
    public let end: Int

    public init?(start: Int, end: Int) {
        guard start >= 1, start <= end else { return nil }
        self.start = start
        self.end = end
    }

    /// `"12"` or `"12-18"`, strictly: ASCII digits only, no spaces, no sign,
    /// no open end, and the range must be valid. The tool's argument is
    /// agent-written text, so anything looser would be a guess about what it
    /// meant.
    public init?(parsing text: String) {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        func number(_ part: Substring) -> Int? {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        guard let first = parts.first.flatMap(number) else { return nil }
        let last: Int
        if parts.count == 2 {
            guard let parsed = number(parts[1]) else { return nil }
            last = parsed
        } else {
            last = first
        }
        self.init(start: first, end: last)
    }

    public var description: String { start == end ? "\(start)" : "\(start)-\(end)" }

    public func contains(_ line: Int) -> Bool { line >= start && line <= end }

    private enum CodingKeys: String, CodingKey { case start, end }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decode(Int.self, forKey: .start)
        let end = try container.decode(Int.self, forKey: .end)
        guard let range = LineRange(start: start, end: end) else {
            throw DecodingError.dataCorruptedError(
                forKey: .end, in: container,
                debugDescription: "not a valid line range: \(start)-\(end)")
        }
        self = range
    }
}

/// Stable identity for one open display panel (ADR 0018 decision 4: "so any
/// client renders it, a future phone client (natter#36) included"). A plain
/// string wrapper, like the other identity newtypes in `Identity.swift`,
/// but not a UUID: panel ids are minted by `NatterDisplay`'s socket server
/// from a short random token, not by `UUID()`, and nothing on the wire needs
/// them to look like one.
public struct PanelID: Codable, Sendable, Hashable, RawRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The one display surface phase B renders (the Changes window,
    /// `NatterApp/ChangesWindow.swift`'s `id`). `SessionServer.showDisplay`
    /// assigns every `showDiff` command this constant id rather than minting
    /// a fresh one per call: there is exactly one panel today, so two
    /// `showDiff` calls in a row update the same panel, not two different
    /// ones. A second panel (natter#204's `present`, natter#205's
    /// `show_file`) is a later issue's problem — see ADR 0018 decision 4.
    ///
    /// Since natter#206 phase B (2026-10-03) `show` draws into canvas
    /// panels of their own (`isCanvasPanel`, `mintCanvas()`); `changes` is
    /// not one of them and stays the Workspace tab.
    public static let changes = PanelID(rawValue: "changes")
}

/// What the agent asked to have shown (ADR 0018 decision 6). natter#206
/// phase B (2026-10-03) adds `show` and its replay form `showElided`; the
/// paragraph below is natter#202's and describes `showDiff`.
///
/// One case this phase (natter#202): `showDiff`, mirroring the `show_diff` MCP tool
/// `NatterDisplay` serves end to end. `present`, `showFile`, `showMarkdown`,
/// `highlight` and `close` arrive with their own issues (natter#204/#205/#206)
/// — an unused case here would be a claim about a tool that does not exist
/// yet. (This used to cite `HarnessKind.copilotCLI` as the same rule at
/// work; that case gained its harness on 2026-12-02, ADR 0023.)
///
/// natter#204 (2026-09-28) gave `showDiff` an optional `lines` range rather
/// than adding a `highlight` case: `displayRequest` is latest-only on the
/// client (`Projection.displayRequest`), so a presentation step's file and
/// its lines must travel as ONE command or the second would overwrite the
/// first. An absent `lines` encodes exactly as before (`{"showDiff":{}}` for
/// a nil path), and a message without it decodes as nil — pinned by
/// `ConversationMessagesCodableTests`.
public enum DisplayCommand: Codable, Sendable, Equatable {
    /// Show the workspace's git diff, or one file's when `path` is given
    /// (relative to the workspace root; nil shows the whole workspace).
    /// `lines` highlights a range of that file's NEW-file line numbers and
    /// scrolls to it; lines outside any changed hunk show the file without a
    /// highlight, which is not an error.
    case showDiff(path: String?, lines: LineRange? = nil)

    /// Render `data` with a bundled canvas template in a panel of its own
    /// (ADR 0019 items 3 and 6, natter#206 phase B). `title` is plain text,
    /// at most `DisplayLimits.maxTitleCharacters`; nil shows the template's
    /// `defaultTitle`. The panel travels beside the command, in
    /// `ServerMessage.display`, like `showDiff`'s.
    case show(template: CanvasTemplateName, data: JSONValue, title: String? = nil)

    /// A `show` whose `data` the replay ring dropped to stay within its byte
    /// budget (ADR 0019 item 8): same panel, template and title, no data. A
    /// client that receives one says the content is no longer available.
    /// Produced only by `NatterServer`'s `ReplayBuffer`; the display socket
    /// refuses it, so the agent cannot send one.
    case showElided(template: CanvasTemplateName, title: String? = nil)

    /// Show a workspace file, read by natter itself, in a canvas panel of its
    /// own through the `code` template (natter#205, ADR 0018 item 8, ADR 0019
    /// item 8): the panel travels beside the command, like `show`'s. `path` is
    /// relative to the workspace and has passed `ReadScope.resolve` on the
    /// server; the app reads it through the same rule again. `lines` is
    /// highlighted and scrolled to.
    case showFile(path: String, lines: LineRange? = nil)

    /// One `present` step's display action for a canvas panel (natter#205):
    /// call that panel's template `step(focus)`. `focus` is the template's own
    /// step payload, a JSON object of at most `DisplayLimits.maxStepFocusBytes`
    /// encoded. The panel is in the command, not only beside it, so the
    /// presentation scheduler's "same as the previous step" rule compares it
    /// too. Produced only by the presentation scheduler; the display socket
    /// refuses it, so the agent cannot send one outside `present`. A panel
    /// the app does not have is ignored there.
    case step(panel: PanelID, focus: JSONValue)
}

/// `Projection.displayRequest`'s payload: which panel, showing what — the
/// pair `ServerMessage.display` carries, folded (ADR 0018, natter#202 phase
/// B). A named struct rather than a bare tuple because `Projection` stores
/// it and `ClientProjection`/`ConversationViewModel` pass it along; a tuple
/// is not `Equatable`-by-default-usable the way call sites here need.
public struct DisplayRequest: Sendable, Equatable {
    public let panel: PanelID
    public let command: DisplayCommand

    public init(panel: PanelID, command: DisplayCommand) {
        self.panel = panel
        self.command = command
    }
}
