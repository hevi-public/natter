import Foundation
import NatterAgent
import NatterProtocol
import NatterSupport
import NatterTestSupport
import NatterTrace
import Testing

/// The replay harness's own parts. A golden test that passes because its harness
/// silently did nothing is worse than no test, so the pieces the goldens rest on
/// are pinned here: the uptake rendezvous, the script's Codable shape, the
/// decision vocabulary, the diff, and the legacy line split.
struct ReplayMachineryTests {
    // MARK: UptakeChannel — the ordering guarantee everything else assumes

    @Test("emit returns only after the consumer has come back for the next element")
    func emitWaitsForUptake() async throws {
        let channel = UptakeChannel<Int>()
        let handled = LockedBox<[Int]>([])
        let consumer = Task {
            while let value = try? await channel.take() {
                handled.mutate { $0.append(value) }
            }
        }
        await channel.emit(1)
        // The contract: by the time `emit` returns, the consumer has finished
        // with the element — which is exactly what lets a replayer advance the
        // clock afterwards without racing the engine.
        #expect(handled.get() == [1])
        await channel.emit(2)
        #expect(handled.get() == [1, 2])
        channel.finish()
        _ = await consumer.value
    }

    @Test("a finished channel ends the consumer and strands no producer")
    func finishReleasesEveryone() async throws {
        let channel = UptakeChannel<Int>()
        channel.finish()
        // No consumer will ever come: emit must not hang.
        await channel.emit(7)
        #expect(try await channel.take() == nil)
        #expect(channel.isFinished)
    }

    @Test("a failed channel throws to its consumer — the dead-recognizer case")
    func failThrows() async throws {
        struct Dead: Error {}
        let channel = UptakeChannel<Int>()
        channel.finish(throwing: Dead())
        await #expect(throws: Dead.self) { try await channel.take() }
    }

    // MARK: ReplayScript

    @Test("a script round-trips through Codable with every case it can carry")
    func scriptRoundTrips() throws {
        let ask = PermissionAsk(
            requestID: "ask-1", toolName: "Bash", displayName: "Bash",
            inputSummary: "swift test", rawArgument: "swift test",
            askedAt: Date(timeIntervalSinceReferenceDate: 3))
        let script = ReplayScript(name: "round-trip", inputs: [
            .sttPartial(t: 0.1, text: "hello"),
            .sttFinal(t: 0.2, text: "Hello."),
            .micLevel(t: 0.3, level: 0.02),
            .tick(t: 0.4),
            .harness(0.5, .ready(session: "s", model: "m")),
            .harness(0.6, .delta("text")),
            .harness(0.7, .blockDone),
            .harness(0.8, .toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false)),
            .harness(0.9, .permissionAsk(ask)),
            .harness(1.0, .permissionCancelled(requestID: "ask-1")),
            .harness(1.1, .turnDone(isError: false, message: nil)),
            .harness(1.2, .died("gone")),
            .playbackStarted(t: 1.3),
            .playbackFinished(t: 1.4),
            .userText(t: 1.5, text: "typed"),
            .control(t: 1.6, action: .micPress),
            .control(t: 1.7, action: .setBargeIn(.off)),
            .decision(t: 1.8, requestID: "ask-1", decision: .allowAlways),
        ])
        let data = try JSONEncoder().encode(script)
        let decoded = try JSONDecoder().decode(ReplayScript.self, from: data)
        #expect(decoded == script)
        // The ask survives the mirror type, stamp included.
        if case .harness(_, let event) = decoded.inputs[8], case .permissionAsk(let mirrored) = event {
            #expect(mirrored.ask == ask)
        } else {
            Issue.record("the permission ask did not survive the round trip")
        }
    }

    @Test("inputs are ordered by stamp, and a tick comes before an input sharing its stamp")
    func tickGridOrdering() {
        let script = ReplayScript.withTickGrid(
            name: "grid", from: 0, to: 1,
            inputs: [.sttFinal(t: 0.5, text: "at a tick"), .userText(t: 0.1, text: "between ticks")])
        #expect(script.inputs.map(\.t) == [0, 0.1, 0.25, 0.5, 0.5, 0.75, 1.0])
        // The tick at 0.5 precedes the final at 0.5: the engine waking up on its
        // own happens before what "arrives at the same time".
        if case .tick = script.inputs[3] {} else { Issue.record("the tick lost its place") }
    }

    @Test("the grid does not drift over a long span")
    func tickGridDoesNotDrift() {
        let script = ReplayScript.withTickGrid(name: "grid", from: 5.38, to: 191.38, inputs: [])
        #expect(script.inputs.first?.t == 5.5)
        #expect(script.inputs.last?.t == 191.25)
        #expect(script.inputs.count == 744)
    }

    // MARK: DecisionTrace

    @Test("the decision trace keeps decisions, drops inputs and diagnostics")
    func decisionsAreFiltered() {
        let events = [
            "stt FINAL [spk=0 turn=0 fin=0] Hello.",
            "endpoint fire [tIdle=1.50 vIdle=inf thr=0.0150/leg via=both]",
            "SEND Hello.",
            "clde ready abcd1234 model=sonnet",
            "tick alive [spk=0 turn=1 fin=0]",
            "app  ui rescue leading n=3",
            "play start",
            "play end reply",
        ].enumerated().map { index, line in
            RecordedEvent(t: Double(index), at: Date(), kind: .raw(line))
        }
        let lines = DecisionTrace.entries(from: events).map(\.line)
        #expect(lines == [
            "endpoint fire [tIdle=1.50 vIdle=inf thr=0.0150/leg via=both]",
            "SEND Hello.",
            "play start",
            "play end reply",
        ])
    }

    @Test("consecutive identical lines collapse, so a stalled state cannot bloat a golden")
    func identicalHoldsCollapse() {
        let hold = "endpoint hold [tIdle=0.25 vIdle=inf thr=0.0150/leg fin=1 vol=0]"
        let events = [hold, hold, "SEND x", hold].enumerated().map { index, line in
            RecordedEvent(t: Double(index), at: Date(), kind: .raw(line))
        }
        #expect(DecisionTrace.entries(from: events).map(\.line) == [hold, "SEND x", hold])
    }

    @Test("rendering uses the recorder's own stamp column, so a golden diffs against a field trace")
    func renderingMatchesTheRecorderColumn() {
        let rendered = DecisionTrace.render([DecisionTrace.Entry(t: 28.84, line: "SEND hello")])
        #expect(rendered == "   28.84 SEND hello\n")
    }

    /// `scripts/diff-decisions.sh` reduces a field capture to the same lines
    /// this type extracts from a replay — that is the entire point of it
    /// (comparing the Air's capture against a fresh run). Two copies of a list
    /// drift, so the script is asked for its own copy and the two are compared.
    @Test("the shell script's decision vocabulary is the same as DecisionTrace's")
    func shellVocabularyMatches() throws {
        let script = Goldens.repositoryRoot.appendingPathComponent("scripts/diff-decisions.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, "--vocabulary"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let fromScript = String(decoding: data, as: UTF8.self)
            .components(separatedBy: "\n")
            .filter { !$0.isEmpty }
        #expect(fromScript == DecisionTrace.vocabulary)
    }

    // MARK: TraceInvariants

    @Test("a SEND with no cause in front of it is a violation")
    func uncausedSendIsAViolation() {
        let events = ["SEND out of nowhere"].map {
            RecordedEvent(t: 1, at: Date(), kind: .raw($0))
        }
        let violations = TraceInvariants.check(events)
        #expect(violations.count == 1)
        #expect(violations.first?.rule == "send-has-a-cause")
    }

    @Test("a think cue between turnDone and the next SEND is a violation")
    func thinkCueAfterTurnDoneIsAViolation() {
        let events = ["endpoint fire [x]", "SEND hi", "clde turnDone err=false", "think cue 1"]
            .enumerated().map { RecordedEvent(t: Double($0.offset), at: Date(), kind: .raw($0.element)) }
        #expect(TraceInvariants.check(events).map(\.rule) == ["no-think-cue-after-turn-done"])
    }

    @Test("cutting a cue after turnDone is the rule working, not breaking")
    func thinkCueCutAfterTurnDoneIsFine() {
        let events = ["endpoint fire [x]", "SEND hi", "clde turnDone err=false",
                      "think cue cut (reply starting)", "play start", "play end reply"]
            .enumerated().map { RecordedEvent(t: Double($0.offset), at: Date(), kind: .raw($0.element)) }
        #expect(TraceInvariants.check(events).isEmpty)
    }

    /// natter#182: the lines each way an ask can close, in the spellings the queue
    /// and the engine write today.
    private func askRule(_ lines: [String]) -> [String] {
        let events = lines.enumerated().map {
            RecordedEvent(t: Double($0.offset), at: Date(), kind: .raw($0.element))
        }
        return TraceInvariants.check(events).filter { $0.rule == "every-ask-resolved-once" }.map(\.detail)
    }

    @Test("an ask closed once, by any of the four ways an ask can close, is clean")
    func everyAskClosedOnceIsClean() {
        #expect(askRule([
            "perm ASK Bash [aaaaaaaa] ls", "perm allowOnce Bash via=voice",
            "perm ASK Read [bbbbbbbb] notes.md", "perm auto-allow Read",
            "perm ASK Write [cccccccc] out.txt", "perm cancelled [cccccccc]",
            "perm ASK Bash [dddddddd] rm build", "perm ASK Edit [eeeeeeee] a.swift",
            "perm deny-all (engine stop) n=2",
            // The agent withdrawing an ask it was just refused is not a second answer.
            "perm cancelled [dddddddd]",
            // Neither are the lines around a decision that do not settle anything.
            "perm decide deny [ffffffff]", "perm decision for unknown id [ffffffff] ignored",
            "perm voice rejected [ffffffff] captured while speaking",
        ]).isEmpty)
    }

    @Test("an unanswered ask, an answer nobody asked for, and a miscounted deny-all are violations",
          .tags(.security))
    func everyAskResolvedOnceViolations() {
        #expect(askRule(["perm ASK Bash [aaaaaaaa] ls"])
                == ["perm ASK Bash [aaaaaaaa] was never answered"])
        #expect(askRule(["perm allowOnce Bash via=voice"])
                == ["perm allowOnce Bash via=voice: no open ask for Bash"])
        #expect(askRule(["perm auto-allow Bash"])
                == ["perm auto-allow Bash: no open ask for Bash"])
        #expect(askRule(["perm ASK Bash [aaaaaaaa] ls", "perm allowOnce Bash via=ui",
                         "perm allowAlways Bash via=typed"])
                == ["perm allowAlways Bash via=typed: no open ask for Bash"])
        #expect(askRule(["perm ASK Bash [aaaaaaaa] ls", "perm ASK Read [bbbbbbbb] x",
                         "perm deny-all (barge-in) n=1"])
                == ["perm deny-all (barge-in) n=1: 2 ask(s) were open"])
        #expect(askRule(["perm ASK Bash [aaaaaaaa] ls", "perm ASK Bash [aaaaaaaa] ls",
                         "perm deny-all (engine stop) n=2"])
                == ["[aaaaaaaa] asked again while still open"])
        // An answer for a different tool does not close the open ask.
        #expect(askRule(["perm ASK Bash [aaaaaaaa] ls", "perm deny Read via=ui"])
                == ["perm deny Read via=ui: no open ask for Read",
                    "perm ASK Bash [aaaaaaaa] was never answered"])
    }

    // MARK: GoldenFile

    @Test("a missing golden fails with the command to create it, and --update writes it")
    func missingGolden() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("golden-\(UUID().uuidString)/trace.golden")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let refused = try GoldenFile.check("a\n", at: url, update: false)
        #expect(!refused.ok)
        #expect(refused.message.contains("NATTER_UPDATE_GOLDENS=1"))
        let written = try GoldenFile.check("a\n", at: url, update: true)
        #expect(written.ok)
        #expect(written.wrote)
        #expect(try String(contentsOf: url, encoding: .utf8) == "a\n")
        #expect(try GoldenFile.check("a\n", at: url, update: false).ok)
    }

    @Test("a mismatch reports a unified diff naming the behaviour change")
    func mismatchDiffs() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("golden-\(UUID().uuidString)/trace.golden")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        _ = try GoldenFile.check("one\ntwo\nthree\n", at: url, update: true)
        let result = try GoldenFile.check("one\ntwo!\nthree\n", at: url, update: false)
        #expect(!result.ok)
        #expect(result.message.contains("-two"))
        #expect(result.message.contains("+two!"))
        #expect(result.message.contains(" one"))
        #expect(result.message.contains("@@"))
    }

    // MARK: LegacyTraceParser

    @Test("the stamp column splits exactly as the recorder wrote it")
    func legacyLineSplits() {
        let line = "   28.84 SEND All right, testing."
        let events = LegacyTraceParser.events(line)
        #expect(events.count == 1)
        #expect(events.first?.t == 28.84)
        #expect(events.first?.kind == .raw("SEND All right, testing."))
    }

    @Test("stt lines become partials and finals with the text after the state bracket")
    func legacySttLines() {
        let text = """
               9.02 stt vol   [spk=0 turn=0 fin=0] All right
              11.98 stt FINAL [spk=0 turn=0 fin=0] All right, testing.
            """
        let script = LegacyTraceParser.parse(text, name: "x").script
        let stt = script.inputs.filter {
            if case .tick = $0 { return false }
            return true
        }
        #expect(stt == [
            .sttPartial(t: 9.02, text: "All right"),
            .sttFinal(t: 11.98, text: "All right, testing."),
        ])
    }

    @Test("a SEND in the source trace is an output and is never replayed")
    func legacySendIsNotAnInput() {
        let text = "   28.84 SEND All right, testing.\n"
        let result = LegacyTraceParser.parse(text, name: "x")
        #expect(result.report.inputs == 0)
        #expect(result.report.outputs["SEND"] == 1)
        #expect(result.report.unparsed.isEmpty)
    }
}
