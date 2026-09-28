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
    public static let changes = PanelID(rawValue: "changes")
}

/// What the agent asked to have shown (ADR 0018 decision 6). One case this
/// phase (natter#202): `showDiff`, mirroring the `show_diff` MCP tool
/// `NatterDisplay` serves end to end. `present`, `showFile`, `showMarkdown`,
/// `highlight` and `close` arrive with their own issues (natter#204/#205/#206)
/// — an unused case here would be a claim about a tool that does not exist
/// yet, the same rule `NatterAgent/README.md` states for
/// `HarnessKind.copilotCLI`.
public enum DisplayCommand: Codable, Sendable, Equatable {
    /// Show the workspace's git diff, or one file's when `path` is given
    /// (relative to the workspace root; nil shows the whole workspace).
    case showDiff(path: String?)
}

/// What answering a `DisplayCommand` produced: the panel that now shows it,
/// or why it could not be shown ("display unavailable: …", ADR 0018
/// consequences — a display failure must never become a voice failure, so
/// this is a value the MCP tool call turns into a tool-level `isError`
/// result, never a thrown error that would abort the turn).
public enum DisplayCommandResult: Codable, Sendable, Equatable {
    case shown(PanelID)
    case failed(String)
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
