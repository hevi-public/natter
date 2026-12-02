import NatterProtocol

/// The words `natter chat` prints that name the agent (2026-12-02). They are
/// built from the agent's `--harness` spelling, so a Claude chat prints what
/// it always printed (`claude: …`, which `scripts/verify-typed.sh` looks for)
/// and a Copilot chat prints `copilot: …`.
enum ChatAgentLines {
    /// What a reply line starts with.
    static func replyPrefix(_ agent: HarnessKind) -> String {
        "\(agent.argumentName): "
    }

    /// The agent's part of the `chat ready (…)` line.
    static func session(_ agent: HarnessKind) -> String {
        "streaming \(agent.argumentName) session"
    }
}
