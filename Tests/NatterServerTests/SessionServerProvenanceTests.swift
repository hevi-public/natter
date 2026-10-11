import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import NatterServer
import Testing

/// natter#243 and natter#245 on the server: an utterance's source becomes the
/// origin of the turn it makes, every row is stamped with the `now` it was
/// appended at, and the wire says the same thing the server's own transcript does.
///
/// `ReplayAndSnapshotTests` already compares the fold with the server after every
/// step, but every step there runs at `ServerFixture.t0`, so a row stamped once and
/// a row stamped each time it changes look alike. Here every step is a different
/// second.
struct SessionServerProvenanceTests {
    private func at(_ seconds: TimeInterval) -> Date { ServerFixture.t0.addingTimeInterval(seconds) }

    // MARK: origin

    @Test("an utterance's source marks the turn it makes — in the server's rows, on the wire, and in a snapshot",
          arguments: [
              (Utterance.Source.typed, TurnOrigin.typed),
              (.voice(segments: ["open the", "file"]), .spoken),
          ])
    func sourceBecomesOrigin(source: Utterance.Source, expected: TurnOrigin) throws {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        _ = fixture.server.receive(
            fixture.envelope(fixture.utterance("open the file", source: source)),
            speech: fixture.quiet, now: at(5))

        #expect(fixture.server.transcript.turns.map(\.origin) == [expected])
        let announced = collector.collected.compactMap { envelope -> ExchangeAccepted? in
            if case .exchangeAccepted(let message) = envelope.body { return message }
            return nil
        }
        #expect(announced.map(\.origin) == [expected])
        let snapshot = fixture.server.snapshot(at: at(6))
        #expect(snapshot.transcript.map(\.origin) == [expected])
        #expect(snapshot.transcript.map(\.createdAt) == [at(5)])
    }

    // MARK: the fold against the server, with the clock moving

    /// One thing that happens to the server, at the second it is given.
    private typealias Step = (name: String, run: (ServerFixture, Date) -> Void)

    private func send(
        _ text: String, source: Utterance.Source, exchangeID: ExchangeID
    ) -> Step {
        ("send \(text)", { fixture, now in
            _ = fixture.server.receive(
                fixture.envelope(fixture.utterance(text, exchangeID: exchangeID, source: source)),
                speech: fixture.quiet, now: now)
        })
    }

    /// One harness event through the reducer, and the two host effects that touch
    /// the transcript applied after it, as `VoiceSession.applyApproval` does.
    private func harness(_ name: String, _ event: HarnessEvent) -> Step {
        (name, { fixture, now in
            let rest = fixture.server.handle(.harness(event, speech: fixture.quiet), now: now)
            for effect in rest {
                switch effect {
                case .approval(.openTurn): fixture.server.markReplyStarted(now: now)
                case .approval(.notice(let text)): fixture.server.postNotice(text, now: now)
                default: break
                }
            }
        })
    }

    @Test("after every step the fold holds the server's rows with the origin and time each was appended with")
    func foldAgreesWhileTheClockMoves() {
        let first = ExchangeID()
        let second = ExchangeID()
        // Seven seconds apart, so no two steps share a second and a stamp that
        // moved with the row cannot hide behind one that did not.
        let steps: [Step] = [
            send("read the notes", source: .voice(segments: ["read the notes"]), exchangeID: first),
            harness("ready", .ready(session: "s-1", model: "m-1")),
            harness("delta", .delta("Let me read the notes file.")),
            harness("more of it", .delta(" One moment.")),
            harness("block end", .blockDone),
            harness("tool", .toolUse(
                name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false)),
            harness("tool block end", .blockDone),
            // Auto-allowed (below): the reducer says it, the host appends the line.
            harness("ask", .permissionAsk(PermissionAsk(
                requestID: "req-1", toolName: "Bash", displayName: "Bash",
                inputSummary: "ls Sources", rawArgument: "ls Sources",
                askedAt: ServerFixture.t0))),
            harness("second reply", .delta("It says Tuesday.")),
            harness("block end again", .blockDone),
            harness("turn done", .turnDone(isError: false, message: nil)),
            send("thanks", source: .typed, exchangeID: second),
            ("barge-in", { fixture, now in
                _ = fixture.server.receive(
                    fixture.envelope(.interrupt(Interrupt(
                        conversationID: ServerFixture.conversationID,
                        reason: .bargeIn(cause: "manual")))),
                    speech: fixture.quiet, now: now)
            }),
        ]

        let fixture = ServerFixture(alwaysAllowed: ["Bash"])
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        for (index, step) in steps.enumerated() {
            let now = at(Double(index) * 7)
            step.run(fixture, now)
            var replayed = Projection()
            for envelope in collector.collected { replayed.apply(envelope) }
            #expect(replayed.state.transcript == fixture.server.snapshot(at: now).transcript,
                    "after \(step.name)")
        }

        let rows = fixture.server.snapshot(at: at(100)).transcript
        #expect(rows.map(\.role) == [.user, .assistant, .notice, .notice, .assistant, .user, .notice])
        #expect(rows.map(\.text) == [
            "read the notes", "Let me read the notes file. One moment.", "[read notes.md…]",
            "[Bash — allowed automatically]", "It says Tuesday.", "thanks", "[interrupted]",
        ])
        #expect(rows.map(\.origin) == [.spoken, nil, nil, nil, nil, .typed, nil])
        // send@0, first delta@14, tool@35 (step 5), the host's line@49 (step 7, the
        // ask), second reply@56 (step 8), the typed send@77, the interrupt@84.
        // "more of it"@21, the seals and the tool block end changed none of them.
        #expect(rows.map(\.createdAt) == [0, 14, 35, 49, 56, 77, 84].map(at))
    }

    @Test("a client caught up by snapshot holds the same origins and times as one that replayed every event")
    func snapshotAgreesWithReplay() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        let steps: [Step] = [
            send("hello", source: .voice(segments: ["hello"]), exchangeID: ExchangeID()),
            harness("delta", .delta("Hi there.")),
            harness("turn done", .turnDone(isError: false, message: nil)),
        ]
        for (index, step) in steps.enumerated() { step.run(fixture, at(Double(index) * 11)) }

        var replayed = Projection()
        for envelope in collector.collected { replayed.apply(envelope) }
        let fromSnapshot = Projection(from: fixture.server.snapshot(at: at(40)))
        #expect(replayed.state == fromSnapshot.state)
        #expect(fromSnapshot.state.transcript.map(\.origin) == [.spoken, nil])
        #expect(fromSnapshot.state.transcript.map(\.createdAt) == [at(0), at(11)])
    }

    @Test("a notice the host posts is stamped with the reading it is posted at, on the server and on the wire")
    func postedNoticeIsStamped() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        fixture.server.postNotice("Setting up the local voices…", now: at(90))
        #expect(fixture.server.transcript.turns.map(\.createdAt) == [at(90)])
        #expect(collector.collected.last?.at == at(90))
        var replayed = Projection()
        for envelope in collector.collected { replayed.apply(envelope) }
        #expect(replayed.state.transcript.map(\.createdAt) == [at(90)])
    }
}
