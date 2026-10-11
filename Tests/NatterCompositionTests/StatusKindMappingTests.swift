@testable import NatterApp
import NatterProtocol
import NatterStyle
import Testing

/// ADR 0022: which look `StatusCapsule` picks. NatterStyle owns what each look IS (its own
/// tests pin every status's tint, text colour and icon); the one decision the view still
/// makes is which `StatusKind` a `ChatStatus` and a waiting approval amount to. A failed
/// turn is shown as failed even with an approval waiting, and a waiting approval overrides
/// every status that has not failed ("Thinking…" would read as "nothing is needed from you").
/// That precedence used to be spread over three `switch`es in the view; it is one function.
struct StatusKindMappingTests {
    private static let failure = ChatStatus.failed(EngineFailure(kind: .harnessDied, message: "claude exited"))
    private static let installing = ChatStatus.installing(InstallProgress(stage: .step, message: "Installing…"))

    @Test("a failed turn is shown as failed, with or without an approval waiting", arguments: [false, true])
    func failedWins(awaiting: Bool) {
        #expect(ChatView.statusKind(for: Self.failure, awaitingApproval: awaiting) == .failed)
    }

    @Test("a waiting approval overrides every status that has not failed", arguments: [
        ChatStatus.idle, .starting, .listening, .thinking, .speaking,
    ])
    func approvalOverrides(status: ChatStatus) {
        #expect(ChatView.statusKind(for: status, awaitingApproval: true) == .awaitingApproval)
    }

    @Test("an installing status is overridden by a waiting approval too")
    func approvalOverridesInstalling() {
        #expect(ChatView.statusKind(for: Self.installing, awaitingApproval: true) == .awaitingApproval)
    }

    @Test("with no approval waiting each status maps to its own look, except that starting and installing share one and thinking has its own", arguments: [
        (ChatStatus.idle, StatusKind.idle), (.starting, .busy), (.listening, .listening),
        (.thinking, .thinking), (.speaking, .speaking),
    ])
    func pipelineMapping(status: ChatStatus, expected: StatusKind) {
        #expect(ChatView.statusKind(for: status, awaitingApproval: false) == expected)
    }

    @Test("an installing status is busy when nothing waits on a person")
    func installingIsBusy() {
        #expect(ChatView.statusKind(for: Self.installing, awaitingApproval: false) == .busy)
    }
}
