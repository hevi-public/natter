@testable import NatterApp
import NatterProtocol
import NatterStyle
import Testing

/// ADR 0022, review follow-up: the words under the status capsule follow the SAME kind as its
/// look. `statusLabel` used to repeat "a failed turn beats a waiting approval" by hand, next
/// to `ChatView.statusKind(for:awaitingApproval:)`, so a change to one copy could have left
/// what the capsule says disagreeing with how it looks. `statusText` takes the kind instead,
/// and these tests pin that it obeys it.

/// One status, the mic and barge-in settings around it, and the words it has always had.
struct StatusWords: Sendable, CustomTestStringConvertible {
    let name: String
    let status: ChatStatus
    var micMode: MicMode = .open
    var micOpen = true
    var bargeIn: BargeInMode = .full
    let expected: String
    var testDescription: String { name }
}

let statusWordRows: [StatusWords] = [
    StatusWords(name: "idle", status: .idle, expected: "Idle"),
    StatusWords(name: "starting", status: .starting, expected: "Starting…"),
    StatusWords(name: "installing shows the installer's own message",
                status: .installing(InstallProgress(stage: .step, message: "Installing voice model… 42%")),
                expected: "Installing voice model… 42%"),
    StatusWords(name: "listening with an open mic", status: .listening, expected: "Listening"),
    StatusWords(name: "listening, push to talk, mic shut", status: .listening, micMode: .pushToTalk,
                micOpen: false, expected: "Mic off — hold Space to talk"),
    StatusWords(name: "listening, toggle, mic shut", status: .listening, micMode: .toggle,
                micOpen: false, expected: "Mic muted — press Space or the stem to talk"),
    StatusWords(name: "listening, toggle, mic open", status: .listening, micMode: .toggle,
                micOpen: true, expected: "Listening"),
    StatusWords(name: "thinking", status: .thinking, expected: "Thinking…"),
    StatusWords(name: "thinking with barge-in off says the mic is ignored", status: .thinking,
                bargeIn: .off, expected: "Thinking… — mic ignored"),
    StatusWords(name: "speaking", status: .speaking, expected: "Speaking"),
    StatusWords(name: "speaking with barge-in off says the mic is paused", status: .speaking,
                bargeIn: .off, expected: "Speaking — mic paused"),
    StatusWords(name: "failed carries the failure message",
                status: .failed(EngineFailure(kind: .harnessDied, message: "claude exited")),
                expected: "Failed: claude exited"),
]

struct StatusLabelTests {
    private static let failure = ChatStatus.failed(EngineFailure(kind: .harnessDied, message: "claude exited"))
    private static let installing = ChatStatus.installing(InstallProgress(stage: .step, message: "Installing…"))
    private static let everyStatus: [ChatStatus] = [
        .idle, .starting, installing, .listening, .thinking, .speaking, failure,
    ]

    private func words(
        _ status: ChatStatus, kind: StatusKind, waiting: Int = 0,
        micMode: MicMode = .open, micOpen: Bool = true, bargeIn: BargeInMode = .full
    ) -> String {
        ChatView.statusText(
            for: status, kind: kind, waiting: waiting, micMode: micMode, micOpen: micOpen, bargeIn: bargeIn)
    }

    @Test("the words say a person is needed exactly when the look does, for every status, with and without approvals waiting",
          arguments: [false, true])
    func agreesWithTheLook(awaiting: Bool) {
        for status in Self.everyStatus {
            let kind = ChatView.statusKind(for: status, awaitingApproval: awaiting)
            let text = words(status, kind: kind, waiting: awaiting ? 2 : 0)
            #expect(text.hasPrefix("Waiting for your approval") == (kind == .awaitingApproval),
                    "\(status), approval waiting: \(awaiting)")
        }
    }

    @Test("the kind decides, not the count: with any look but the waiting one the words never become the waiting text",
          arguments: [StatusKind.idle, .busy, .thinking, .listening, .speaking, .failed])
    func theKindDecides(kind: StatusKind) {
        #expect(!words(.thinking, kind: kind, waiting: 3).hasPrefix("Waiting for your approval"))
    }

    @Test("a failed turn says so, with or without an approval waiting", arguments: [0, 2])
    func failedSaysSo(waiting: Int) {
        let kind = ChatView.statusKind(for: Self.failure, awaitingApproval: waiting > 0)
        #expect(words(Self.failure, kind: kind, waiting: waiting) == "Failed: claude exited")
    }

    @Test("the waiting text names the queue only when more than one approval waits", arguments: [
        (1, "Waiting for your approval"), (2, "Waiting for your approval (2)"), (5, "Waiting for your approval (5)"),
    ])
    func waitingNamesTheQueue(waiting: Int, expected: String) {
        #expect(words(.thinking, kind: .awaitingApproval, waiting: waiting) == expected)
    }

    @Test("without an approval waiting each status keeps the words it always had", arguments: statusWordRows)
    func wordsWithoutAnApproval(row: StatusWords) {
        let kind = ChatView.statusKind(for: row.status, awaitingApproval: false)
        #expect(words(row.status, kind: kind, micMode: row.micMode, micOpen: row.micOpen, bargeIn: row.bargeIn) == row.expected)
    }
}
