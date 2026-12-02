import NatterProtocol
import Testing
@testable import NatterApp

/// The app's sentences that name the agent name the one that is answering
/// (2026-12-02), and say of Copilot only what ADR 0023 decision 5 measured.
struct AgentWordingTests {
    /// Every sentence built from an agent, for that agent.
    private static func sentences(_ agent: HarnessKind) -> [String] {
        [AgentWording.reachHeader(agent), AgentWording.workspaceHelp(agent)]
            + BargeInMode.allCases.flatMap {
                [AgentWording.bargeInHint($0, agent: agent), AgentWording.bargeInFootnote($0, agent: agent)]
            }
            + CapabilityLevel.allCases.map { AgentWording.capabilityFootnote($0, agent: agent) }
    }

    @Test("no sentence about one agent names another", arguments: HarnessKind.allCases)
    func namesOnlyItsOwnAgent(agent: HarnessKind) {
        for other in HarnessKind.allCases where other != agent {
            for sentence in Self.sentences(agent) {
                #expect(!sentence.contains(other.shortName), "\(sentence)")
            }
        }
    }

    @Test("the sentences that name an agent name the one answering", arguments: HarnessKind.allCases)
    func namesTheAgent(agent: HarnessKind) {
        let name = agent.shortName
        #expect(AgentWording.reachHeader(agent) == "\(name)'s reach")
        #expect(AgentWording.workspaceHelp(agent).contains(name))
        #expect(AgentWording.bargeInHint(.full, agent: agent).contains(name))
        #expect(AgentWording.bargeInHint(.off, agent: agent).contains(name))
        for mode in BargeInMode.allCases {
            #expect(AgentWording.bargeInFootnote(mode, agent: agent).contains(name))
        }
        for level in CapabilityLevel.allCases {
            #expect(AgentWording.capabilityFootnote(level, agent: agent).contains(name))
        }
    }

    @Test("a Claude chat reads as it did before there was a second agent")
    func claudeWordingUnchanged() {
        #expect(AgentWording.reachHeader(.claudeCLI) == "Claude's reach")
        #expect(AgentWording.workspaceHelp(.claudeCLI) == "Choose the folder Claude works in")
        #expect(AgentWording.bargeInHint(.full, agent: .claudeCLI)
            == "Talking over Claude interrupts it (⌘B to turn off)")
        #expect(AgentWording.capabilityFootnote(.editWorkspace, agent: .claudeCLI)
            == "Claude can edit files inside the workspace folder. Shell commands and everything outside stay blocked.")
        #expect(AgentWording.capabilityFootnote(.fullAgent, agent: .claudeCLI)
            == "Claude can edit files and run shell commands in the workspace. Use only in folders you trust it with.")
    }

    @Test("Copilot's Edit note does not say the shell is blocked, and says a shell command can write a file")
    func copilotEditAdmitsTheShellWrite() {
        let note = AgentWording.capabilityFootnote(.editWorkspace, agent: .copilotCLI)
        #expect(!note.contains("blocked"))
        #expect(note.contains("shell command that writes to a file"))
    }

    @Test("Copilot's ask-for-everything note does not promise an ask before every shell command")
    func copilotReadOnlyDoesNotOverclaim() {
        let note = AgentWording.capabilityFootnote(.readOnly, agent: .copilotCLI)
        #expect(!note.contains("every"))
        #expect(note.contains("Copilot itself decides"))
    }

    @Test("Copilot's Full agent note says there is none, and promises no unasked shell")
    func copilotHasNoFullAgent() {
        #expect(!HarnessKind.copilotCLI.capabilityLevels.contains(.fullAgent))
        let note = AgentWording.capabilityFootnote(.fullAgent, agent: .copilotCLI)
        #expect(note.contains("no Full agent"))
        #expect(!note.contains("run shell commands"))
    }

    @Test("the note under the always-allow rules names no agent, since the list holds every agent's rules")
    func permissionsFooterNamesNoAgent() {
        for agent in HarnessKind.allCases {
            #expect(!AgentWording.toolPermissionsFooter.contains(agent.shortName))
        }
        #expect(AgentWording.toolPermissionsFooter.contains("the same agent"))
    }
}
