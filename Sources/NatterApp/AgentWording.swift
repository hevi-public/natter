import NatterProtocol

/// The sentences in the app that name the agent, built from the agent that is
/// answering (2026-12-02; until then they all said "Claude", whichever agent a
/// chat ran). Kept apart from the views so each can be read and tested as a
/// string. What they claim about Copilot is ADR 0023 decision 5 and no more.
nonisolated enum AgentWording {
    /// The settings sheet's header over the workspace and capability rows.
    static func reachHeader(_ agent: HarnessKind) -> String {
        "\(agent.shortName)'s reach"
    }

    /// The folder chip's tooltip while no folder is chosen.
    static func workspaceHelp(_ agent: HarnessKind) -> String {
        "Choose the folder \(agent.shortName) works in"
    }

    /// The barge-in menu's tooltip.
    static func bargeInHint(_ mode: BargeInMode, agent: HarnessKind) -> String {
        let name = agent.shortName
        switch mode {
        case .full: return "Talking over \(name) interrupts it (⌘B to turn off)"
        case .speechOnly: return "Only recognized words interrupt, not noise (⌘B to turn off)"
        case .off: return "\(name) finishes its reply; the mic is paused while it speaks (⌘B to turn back on)"
        }
    }

    /// The settings sheet's note under the barge-in picker.
    static func bargeInFootnote(_ mode: BargeInMode, agent: HarnessKind) -> String {
        let name = agent.shortName
        switch mode {
        case .full:
            return "Talk over \(name) to cut it off — a moment of sound is enough, so a reply stops almost as soon as you start. Best in a quiet room."
        case .speechOnly:
            return "Only recognized words interrupt, never noise alone. About a second and a half slower to react, but the TV and the dishwasher stop cutting \(name) off."
        case .off:
            return "Nothing you say interrupts, and the mic is paused entirely while \(name) speaks — so you also can't be misheard over its own voice. The Interrupt button, typing, and the talk key still cut in."
        }
    }

    /// The settings sheet's note under the capability picker.
    ///
    /// Copilot's differ in substance, not only in the name (ADR 0023 decision
    /// 5, measured 2026-12-02): Copilot runs some shell commands without
    /// asking at every level, at Edit a shell command that writes a file
    /// counts as an edit, and it has no Full agent. The sheet's picker still
    /// lists Full agent for a Copilot chat, so that case says what happens.
    static func capabilityFootnote(_ level: CapabilityLevel, agent: HarnessKind) -> String {
        switch agent {
        case .claudeCLI:
            switch level {
            case .readOnly:
                return "Claude asks before every edit, shell command, or other action that needs permission — nothing is pre-approved."
            case .editWorkspace:
                return "Claude can edit files inside the workspace folder. Shell commands and everything outside stay blocked."
            case .fullAgent:
                return "Claude can edit files and run shell commands in the workspace. Use only in folders you trust it with."
            }
        case .copilotCLI:
            switch level {
            case .readOnly:
                return "Nothing is pre-approved: Copilot asks before an edit or any other action it thinks needs permission. Copilot itself decides which shell commands need none, such as one that only reads a file in the workspace."
            case .editWorkspace:
                return "Copilot can write files in the workspace folder without asking, with its edit tool or with a shell command that writes to a file. Other shell commands ask first, unless Copilot decides they need no permission."
            case .fullAgent:
                return "Copilot has no Full agent. A Copilot chat set to it runs as Edit workspace."
            }
        }
    }

    /// The settings sheet's note under the always-allow rules. The list shows
    /// every agent's rules, so this names none of them.
    static let toolPermissionsFooter =
        "Anything the agent isn't already allowed to use asks first, in the chat — "
        + "answer with the buttons or by saying yes or no. \"Always allow\" applies to "
        + "every conversation with the same agent and persists across launches; removing a rule here "
        + "takes effect for conversations started afterwards."
}
