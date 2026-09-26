import Foundation
import NatterProtocol
import Testing
@testable import NatterApprovals

/// Pins the transcript's tool line to the approval announcement (natter#167):
/// one composer, `description(object:)`, rendered twice. The line on screen is
/// what lets the user match what they approved against what happened, so the
/// two drifting apart is an approval-path failure, not a cosmetic one — hence
/// `.security` on the agreement tests.
struct ToolLineDescriptionTests {
    @Test("the written line is the spoken template's own words, for every narration row",
          .tags(.security), arguments: NarrationCase.all)
    func writtenIsTheSpokenTemplate(_ row: NarrationCase) throws {
        let ask = try makeAsk(tool: row.tool, inputJSON: row.inputJSON)
        #expect(ask.spokenAnnouncement == "The agent wants to \(ask.writtenDescription). Allow it?")
    }

    /// The reducer has a tool call, not an ask; the static entry must describe
    /// it exactly as the ask for the same call would be described.
    @Test("a call with no ask is described exactly as its ask would be",
          .tags(.security), arguments: NarrationCase.all)
    func callMatchesAsk(_ row: NarrationCase) throws {
        let ask = try makeAsk(tool: row.tool, inputJSON: row.inputJSON)
        let line = PermissionAsk.writtenDescription(
            toolName: ask.toolName, rawArgument: ask.rawArgument,
            rawArgumentIsStructured: ask.rawArgumentIsStructured)
        #expect(line == ask.writtenDescription)
    }

    /// The risk clauses and the partial marker are part of the description, not
    /// of the spoken frame, so the screen carries them too.
    @Test("a raised clause and the partial marker reach the written line", .tags(.security))
    func clausesAreWritten() {
        let line = PermissionAsk.writtenDescription(
            toolName: "Bash", rawArgument: "rm -rf /tmp/build && echo cleaned",
            rawArgumentIsStructured: false)
        #expect(line == "run rm build, and more of the command, deleting files")
    }

    @Test("what the written line says, for the shapes the transcript shows most")
    func examples() throws {
        let issue = #"{"issue_number":126,"labels":["bug"],"method":"update","owner":"hevi-public","repo":"natter"}"#
        let cases: [(tool: String, raw: String, structured: Bool, line: String)] = [
            ("mcp__github__issue_write", issue, true,
             "use GitHub to issue write: update issue 126, owner hevi-public, repo natter, with labels"),
            ("Read", "/Users/hevi/notes.md", false, "read notes.md"),
            ("Bash", "ls Sources", false, "run ls Sources"),
            // No argument to name: the tool name, as the announcement says it.
            ("Read", "", false, "use Read"),
        ]
        for c in cases {
            #expect(PermissionAsk.writtenDescription(
                toolName: c.tool, rawArgument: c.raw, rawArgumentIsStructured: c.structured)
                == c.line)
        }
    }
}
