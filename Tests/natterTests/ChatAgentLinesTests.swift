import NatterProtocol
import Testing
@testable import natter

/// What `natter chat` prints that names the agent (2026-12-02).
struct ChatAgentLinesTests {
    @Test("a Claude chat's reply line starts `claude: `, the prefix verify-typed.sh looks for")
    func claudePrefixUnchanged() {
        #expect(ChatAgentLines.replyPrefix(.claudeCLI) == "claude: ")
        #expect(ChatAgentLines.session(.claudeCLI) == "streaming claude session")
    }

    @Test("a Copilot chat's reply line starts `copilot: ` and its ready line says copilot")
    func copilotPrefix() {
        #expect(ChatAgentLines.replyPrefix(.copilotCLI) == "copilot: ")
        #expect(ChatAgentLines.session(.copilotCLI) == "streaming copilot session")
    }

    @Test("a reply line starts with the name --harness takes", arguments: HarnessKind.allCases)
    func prefixIsTheArgumentName(kind: HarnessKind) {
        #expect(ChatAgentLines.replyPrefix(kind) == kind.argumentName + ": ")
    }
}
