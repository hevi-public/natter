import Foundation

/// Which agent runs a conversation (ADR 0023).
///
/// In NatterProtocol since 2026-12-02 because `ConversationConfig` carries it
/// on the wire and in the stored record; it was NatterAgent's while there was
/// one harness and nothing to choose. The raw values are persisted.
public enum HarnessKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Claude Code: `claude -p` speaking stream-json (`ClaudeCLIHarness`).
    case claudeCLI
    /// GitHub Copilot CLI: `copilot --acp` speaking the Agent Client Protocol
    /// (`CopilotCLIHarness`).
    case copilotCLI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCLI: return "Claude Code"
        case .copilotCLI: return "GitHub Copilot"
        }
    }

    /// The agent's name as a sentence about it says it ("Talk over Copilot to
    /// cut it off"): the one word people call it by, where `displayName` is
    /// the product's name for a menu row. Added 2026-12-02 so that wording
    /// names the agent that is answering instead of always Claude.
    public var shortName: String {
        switch self {
        case .claudeCLI: return "Claude"
        case .copilotCLI: return "Copilot"
        }
    }

    /// The spelling `natter chat --harness` takes.
    public var argumentName: String {
        switch self {
        case .claudeCLI: return "claude"
        case .copilotCLI: return "copilot"
        }
    }

    /// The capability levels a conversation with this agent offers.
    ///
    /// Copilot has no Full agent (owner decision, 2026-12-02; ADR 0023
    /// decision 5): that level means a shell that runs unasked inside a
    /// sandbox, and Copilot has no sandbox natter can use, so the level would
    /// promise more than Edit and do exactly the same.
    public var capabilityLevels: [CapabilityLevel] {
        switch self {
        case .claudeCLI: return CapabilityLevel.allCases
        case .copilotCLI: return [.readOnly, .editWorkspace]
        }
    }

    /// `level` if this agent offers it, else the widest level it does offer
    /// that is no wider than `level`. Never widens.
    public func clamped(_ level: CapabilityLevel) -> CapabilityLevel {
        if capabilityLevels.contains(level) { return level }
        return level == .fullAgent ? .editWorkspace : .readOnly
    }

    public init?(argumentName: String) {
        guard let kind = Self.allCases.first(where: { $0.argumentName == argumentName }) else { return nil }
        self = kind
    }
}
