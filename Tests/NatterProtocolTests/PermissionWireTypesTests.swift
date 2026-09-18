import Foundation
import NatterProtocol
import Testing

/// `PermissionDecision`'s raw values are persisted by `ToolPermissionStore`
/// (SpeechChatCore) — a renamed case would silently stop matching every
/// already-recorded "always allow" rule on disk, so they are pinned here as
/// well as round-tripped.
struct PermissionDecisionCodableTests {
    @Test("raw values are unchanged — ToolPermissionStore persists them", arguments: [
        (PermissionDecision.allowOnce, "allowOnce"),
        (.allowAlways, "allowAlways"),
        (.deny, "deny"),
    ])
    func rawValuesPinned(decision: PermissionDecision, expected: String) {
        #expect(decision.rawValue == expected)
    }

    @Test("every case round-trips through JSON as its bare raw string", arguments: [
        PermissionDecision.allowOnce, .allowAlways, .deny,
    ])
    func roundTrips(decision: PermissionDecision) throws {
        let data = try JSONEncoder().encode(decision)
        #expect(try JSONDecoder().decode(PermissionDecision.self, from: data) == decision)
        #expect(String(data: data, encoding: .utf8) == "\"\(decision.rawValue)\"")
    }
}

struct PermissionAskCodableTests {
    @Test("round-trips through JSON with every field intact, including the defaulted ones")
    func roundTrips() throws {
        let ask = PermissionAsk(
            requestID: "req-1",
            toolName: "Bash",
            displayName: "Bash",
            inputSummary: "run `ls`",
            rawArgument: "ls -la",
            rawArgumentIsStructured: false,
            askedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let data = try JSONEncoder().encode(ask)
        let decoded = try JSONDecoder().decode(PermissionAsk.self, from: data)
        #expect(decoded == ask)
    }

    @Test("id is the request id, per Identifiable")
    func idIsRequestID() {
        let ask = PermissionAsk(requestID: "abc", toolName: "Bash", displayName: "Bash", inputSummary: "x")
        #expect(ask.id == "abc")
    }

    @Test("the defaulted init leaves rawArgument empty and rawArgumentIsStructured false")
    func defaultsApply() {
        let ask = PermissionAsk(requestID: "abc", toolName: "Bash", displayName: "Bash", inputSummary: "x")
        #expect(ask.rawArgument == "")
        #expect(ask.rawArgumentIsStructured == false)
    }
}
