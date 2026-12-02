import NatterProtocol
import Testing

/// The one-word name sentences about an agent use (2026-12-02).
struct HarnessKindShortNameTests {
    @Test("each agent is called by its own one-word name")
    func shortNames() {
        #expect(HarnessKind.claudeCLI.shortName == "Claude")
        #expect(HarnessKind.copilotCLI.shortName == "Copilot")
    }

    @Test("no agent's short name is another agent's", arguments: HarnessKind.allCases)
    func shortNameIsItsOwn(kind: HarnessKind) {
        for other in HarnessKind.allCases where other != kind {
            #expect(kind.shortName != other.shortName)
        }
    }
}
