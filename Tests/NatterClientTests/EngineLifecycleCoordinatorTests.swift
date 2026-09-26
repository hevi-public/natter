import Foundation
import Testing

@testable import NatterClient

// EngineLifecycleCoordinator — the orderings the GUI cannot be made to reproduce on
// demand (PR 7.1; hazard ledger G6/H10, R3, R4, R6, R7 in
// `docs/archive/actor-refactor-spec.md` Part C).
//
// The whole point of extracting the machine is that a fake engine can park inside
// `stop()` for as long as a test likes, so "the old engine finished stopping before
// the new one was built" becomes an assertion instead of a comment. Everything here
// is MainActor, as the product is, so the journal order is the real order.

// MARK: - Fakes

/// The two facts the coordinator reads off a stopped engine, plus a tag so a settle
/// can assert WHICH engine's final state it was handed.
struct FakeFinalState: LifecycleFinalState {
    var diedOnItsOwn = false
    var unsentSpeech: String?
    var tag = ""
}

/// Ordered record of everything that happened, across engines and closures. Order is
/// the property under test almost everywhere, so one shared log beats per-object
/// counters.
@MainActor
final class Journal {
    private(set) var lines: [String] = []
    func note(_ line: String) { lines.append(line) }
}

/// An engine whose `stop()` takes exactly as long as the test wants: with
/// `blockStop`, it parks on a continuation until `releaseStop()`.
@MainActor
final class FakeLifecycleEngine: LifecycleEngine {
    typealias FinalState = FakeFinalState

    let name: String
    private let journal: Journal
    private var scriptedFinal: FakeFinalState
    private var stopIsBlocked: Bool
    private var stopGate: CheckedContinuation<Void, Never>?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(
        _ name: String, journal: Journal,
        final: FakeFinalState = FakeFinalState(), blockStop: Bool = false
    ) {
        self.name = name
        self.journal = journal
        self.scriptedFinal = final
        self.stopIsBlocked = blockStop
    }

    /// True while a chain op is parked inside this engine's `stop()`.
    var isParkedInStop: Bool { stopGate != nil }

    func beginStart() async {
        startCount += 1
        journal.note("\(name) start")
    }

    func stop() async -> FakeFinalState {
        stopCount += 1
        journal.note("\(name) stop-begin")
        if stopIsBlocked {
            await withCheckedContinuation { stopGate = $0 }
        }
        journal.note("\(name) stop-end")
        var final = scriptedFinal
        final.tag = name
        return final
    }

    /// Lets a parked `stop()` finish (and un-blocks any later one).
    func releaseStop() {
        stopIsBlocked = false
        let gate = stopGate
        stopGate = nil
        gate?.resume()
    }
}

/// Lets the chain's tasks run without finishing them: enough yields for an op to
/// reach its first real suspension (the engine's `stop()`), not enough to invent a
/// wait for something that never happens.
@MainActor
func pumpChain(_ turns: Int = 12) async {
    for _ in 0..<turns { await Task.yield() }
}

// MARK: - Serialization

/// Teardown of one engine strictly precedes startup of its successor, even when the
/// gestures arrive faster than a stop completes. (G6/H10, the reason the FIFO chain
/// exists at all.)
@MainActor
struct EngineLifecycleSerializationTests {
    @Test("a config swap builds its successor only after the old engine has finished stopping")
    func swapWaitsForTheOldStop() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let old = FakeLifecycleEngine("old", journal: journal, blockStop: true)
        let conversation = UUID()

        coordinator.reconfigure(
            stopping: old, conversation: conversation,
            settle: { journal.note("settle \($0.tag)") },
            build: { _, _ in journal.note("build"); return true },
            restart: { journal.note("restart") }
        )
        await pumpChain()
        // The window the app paints a spinner over: stop in flight, nothing built.
        #expect(old.isParkedInStop)
        #expect(journal.lines == ["old stop-begin"])

        old.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(journal.lines == ["old stop-begin", "old stop-end", "settle old", "build"])
    }

    @Test("a start requested while a stop is in flight runs once, after that stop")
    func startDuringStopIsHonouredOnce() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)

        coordinator.stop(engine) { journal.note("settle \($0.tag)") }
        await pumpChain()
        #expect(engine.isParkedInStop)
        // Start pressed while the stop is still parked: the intent is recorded
        // synchronously, the op queues behind the stop.
        coordinator.start { engine }
        engine.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(journal.lines == ["e stop-begin", "e stop-end", "settle e", "e start"])
        #expect(engine.startCount == 1)   // honoured ONCE — not per queued op
    }

    @Test("a superseded swap never builds, and the last swap's successor is the one built")
    func supersededSwapNeverBuilds() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        // Two Apply gestures inside the first swap's stop+construct window: today the
        // second one captures the SAME dying engine, because the first has not
        // published a replacement yet (accepted delta E.2.8).
        let old = FakeLifecycleEngine("old", journal: journal, blockStop: true)
        let conversation = UUID()

        for attempt in 1...2 {
            coordinator.reconfigure(
                stopping: old, conversation: conversation,
                settle: { _ in journal.note("settle \(attempt)") },
                build: { _, _ in journal.note("build \(attempt)"); return true },
                restart: {}
            )
            if attempt == 1 { await pumpChain() }
        }
        old.releaseStop()
        await coordinator.quiesceForTesting()

        // Both teardowns ran (the engine's own stop is idempotent); only the LAST
        // gesture's construction did — nothing resurrects an obsolete engine.
        #expect(journal.lines.filter { $0.hasPrefix("build") } == ["build 2"])
        #expect(journal.lines.first == "old stop-begin")
        #expect(old.stopCount == 2)
    }

    @Test("a build that finds no conversation record stops the op before any restart")
    func buildFailureSuppressesRestart() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let old = FakeLifecycleEngine("old", journal: journal)

        coordinator.start { old }                      // intent: running
        await coordinator.quiesceForTesting()
        coordinator.reconfigure(
            stopping: old, conversation: UUID(),
            settle: { _ in },
            build: { _, _ in journal.note("build refused"); return false },
            restart: { journal.note("restart") }
        )
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build refused"))
        #expect(!journal.lines.contains("restart"))
    }
}

// MARK: - Run intent

/// The restart decision is the user's LAST gesture, re-read at op time — never a
/// per-op observation that supersession can lose. (R4, review P3/F1.)
@MainActor
struct EngineLifecycleRunIntentTests {
    private func swapRecording(
        _ coordinator: EngineLifecycleCoordinator<FakeLifecycleEngine>,
        stopping engine: FakeLifecycleEngine?, journal: Journal
    ) {
        coordinator.reconfigure(
            stopping: engine, conversation: UUID(),
            settle: { _ in },
            build: { _, _ in journal.note("build"); return true },
            restart: { journal.note("restart") }
        )
    }

    @Test("a config swap on a running conversation restarts its replacement")
    func runningSwapRestarts() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal)

        coordinator.start { engine }
        await coordinator.quiesceForTesting()
        swapRecording(coordinator, stopping: engine, journal: journal)
        await coordinator.quiesceForTesting()

        #expect(journal.lines == ["e start", "e stop-begin", "e stop-end", "build", "restart"])
    }

    @Test("a .failed final state vetoes the auto-restart of a config swap")
    func failedFinalVetoesRestart() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine(
            "e", journal: journal, final: FakeFinalState(diedOnItsOwn: true))

        coordinator.start { engine }
        await coordinator.quiesceForTesting()
        #expect(coordinator.runIntentForTesting)
        swapRecording(coordinator, stopping: engine, journal: journal)
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build"))
        #expect(!journal.lines.contains("restart"))
        // The veto is written into the intent itself, so it also survives into a
        // follow-on swap's restart decision (H5's coalesced-.failed hazard).
        #expect(!coordinator.runIntentForTesting)
    }

    @Test("a .failed veto survives supersession, and a later explicit Start clears it")
    func failedVetoSurvivesSupersessionAndIsClearedByStart() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let dead = FakeLifecycleEngine(
            "dead", journal: journal,
            final: FakeFinalState(diedOnItsOwn: true), blockStop: true)
        let conversation = UUID()

        coordinator.start { dead }
        await pumpChain()
        // First swap learns the engine died; the second supersedes it before it can
        // build. The knowledge must not die with the superseded op (review F1).
        coordinator.reconfigure(
            stopping: dead, conversation: conversation,
            settle: { _ in }, build: { _, _ in true }, restart: { journal.note("restart 1") })
        await pumpChain()
        coordinator.reconfigure(
            stopping: nil, conversation: conversation,
            settle: { _ in }, build: { _, _ in true }, restart: { journal.note("restart 2") })
        dead.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(!journal.lines.contains("restart 1"))
        #expect(!journal.lines.contains("restart 2"))
        #expect(!coordinator.runIntentForTesting)

        coordinator.start { dead }   // an explicit Start is the only thing that resets it
        await coordinator.quiesceForTesting()
        #expect(coordinator.runIntentForTesting)
    }

    @Test("a Stop landing after an Apply leaves the replacement stopped")
    func stopAfterApplyWins() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)

        coordinator.start { engine }
        await pumpChain()
        swapRecording(coordinator, stopping: engine, journal: journal)
        // Stop pressed while the swap is mid-flight: gesture order is Apply → Stop, so
        // the session must end STOPPED even though the swap's restart op would enqueue
        // after the stop op. (review P3 — the hole a start-suppression epoch left open.)
        coordinator.stop(engine) { _ in journal.note("settle stop") }
        engine.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build"))
        #expect(!journal.lines.contains("restart"))
        #expect(!coordinator.runIntentForTesting)
    }

    @Test("a selection change never auto-starts the engine it builds")
    func selectionNeverRestarts() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal)
        let from = UUID()
        let to = UUID()

        coordinator.start { engine }
        await coordinator.quiesceForTesting()
        coordinator.switchSelection(
            stopping: engine, from: from, to: to,
            settle: { _, _ in }, drainUnsentSpeech: { _, _, _ in },
            build: { _ in journal.note("build") })
        await coordinator.quiesceForTesting()

        #expect(journal.lines == ["e start", "e stop-begin", "e stop-end", "build"])
        #expect(!coordinator.runIntentForTesting)
    }

    @Test("termination suppresses new starts and new constructions")
    func terminatingSuppressesStarts() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal)

        await coordinator.shutdownForTermination(stopping: nil) { _ in }
        #expect(coordinator.isTerminating)

        // Quit is in progress: nothing may start a pipeline or construct an engine —
        // a wasRunning restart at exit would launch subprocesses on the way out (R7).
        coordinator.start { engine }
        coordinator.reconfigure(
            stopping: nil, conversation: UUID(),
            settle: { _ in }, build: { _, _ in journal.note("build"); return true },
            restart: { journal.note("restart") })
        coordinator.switchSelection(
            stopping: nil, from: nil, to: UUID(),
            settle: { _, _ in }, drainUnsentSpeech: { _, _, _ in },
            build: { _ in journal.note("build select") })
        await coordinator.quiesceForTesting()

        #expect(journal.lines.isEmpty)
        #expect(engine.startCount == 0)
    }
}

// MARK: - Carried speech

/// Recognized-but-unsent words live only in the engine, so a swap harvests them or
/// they are lost — and the harvest must not outlive the selection that produced it.
/// (R6, review F2/P5.)
@MainActor
struct EngineLifecycleCarriedSpeechTests {
    /// Leaves words sitting in the stash. A swap harvests them from the old engine and
    /// is superseded before it can build; the superseding swap then finds no record to
    /// build for (the conversation was deleted while the swap was in flight), and a
    /// build that did not happen must not eat the words.
    private func strandWords(
        _ text: String, conversation: UUID, journal: Journal,
        in coordinator: EngineLifecycleCoordinator<FakeLifecycleEngine>
    ) async {
        let old = FakeLifecycleEngine(
            "old", journal: journal, final: FakeFinalState(unsentSpeech: text), blockStop: true)
        coordinator.reconfigure(
            stopping: old, conversation: conversation,
            settle: { _ in }, build: { _, _ in journal.note("build superseded"); return true },
            restart: {})
        await pumpChain()
        coordinator.reconfigure(      // supersedes the one above before it constructs
            stopping: nil, conversation: conversation,
            settle: { _ in },
            build: { _, carried in
                journal.note("build refused carried=\(carried ?? "nil")")
                return false
            },
            restart: {})
        old.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(!journal.lines.contains("build superseded"))
        #expect(journal.lines.contains("build refused carried=\(text)"))
    }

    @Test("a superseded swap's harvest reaches the engine the superseding swap builds")
    func supersededHarvestReachesTheSuccessor() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let conversation = UUID()
        let old = FakeLifecycleEngine(
            "old", journal: journal,
            final: FakeFinalState(unsentSpeech: "words in flight"), blockStop: true)

        // Two picker flips on the same chat: the first harvests the words and is
        // superseded before it can build, the second is the one that builds. The words
        // are stashed BEFORE the supersession check precisely so this works — a
        // mid-utterance settings tweak must not eat them (R6).
        coordinator.reconfigure(
            stopping: old, conversation: conversation,
            settle: { _ in }, build: { _, _ in journal.note("build 1"); return true },
            restart: {})
        await pumpChain()
        coordinator.reconfigure(
            stopping: nil, conversation: conversation,
            settle: { _ in },
            build: { _, carried in journal.note("build 2 carried=\(carried ?? "nil")"); return true },
            restart: {})
        old.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(!journal.lines.contains("build 1"))
        #expect(journal.lines.contains("build 2 carried=words in flight"))
        #expect(coordinator.carriedSpeechForTesting == nil)
    }

    @Test("a swap hands the old engine's unsent words straight to its successor")
    func sameSwapCarriesWordsForward() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let old = FakeLifecycleEngine(
            "old", journal: journal, final: FakeFinalState(unsentSpeech: "half a sentence"))

        coordinator.reconfigure(
            stopping: old, conversation: UUID(),
            settle: { _ in },
            build: { _, carried in journal.note("build carried=\(carried ?? "nil")"); return true },
            restart: {})
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build carried=half a sentence"))
        #expect(coordinator.carriedSpeechForTesting == nil)   // consumed, not duplicated
    }

    @Test("words stranded by a superseded swap reach the next successor for the same conversation")
    func strandedWordsReachTheSameConversation() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let conversation = UUID()

        await strandWords("mid-utterance tweak", conversation: conversation,
                          journal: journal, in: coordinator)
        #expect(coordinator.carriedSpeechForTesting?.text == "mid-utterance tweak")

        coordinator.reconfigure(
            stopping: nil, conversation: conversation,
            settle: { _ in },
            build: { _, carried in journal.note("build carried=\(carried ?? "nil")"); return true },
            restart: {})
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build carried=mid-utterance tweak"))
        #expect(coordinator.carriedSpeechForTesting == nil)
    }

    @Test("a swap for a DIFFERENT conversation never inherits the stranded words")
    func strandedWordsNeverCrossConversations() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let mine = UUID()
        let other = UUID()

        await strandWords("my words", conversation: mine, journal: journal, in: coordinator)
        coordinator.reconfigure(
            stopping: nil, conversation: other,
            settle: { _ in },
            build: { _, carried in journal.note("build carried=\(carried ?? "nil")"); return true },
            restart: {})
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build carried=nil"))
        #expect(coordinator.carriedSpeechForTesting?.conversationID == mine)   // still stashed
    }

    @Test("a selection change drains both sources into the OLD conversation, after the settle")
    func selectionDrainsTheStash() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let oldID = UUID()
        let newID = UUID()

        await strandWords("stranded", conversation: oldID, journal: journal, in: coordinator)
        let engine = FakeLifecycleEngine(
            "live", journal: journal, final: FakeFinalState(unsentSpeech: "final words"))
        coordinator.switchSelection(
            stopping: engine, from: oldID, to: newID,
            settle: { convoID, _ in journal.note("settle \(convoID == oldID ? "old" : "?")") },
            drainUnsentSpeech: { convoID, carried, pending in
                journal.note(
                    "drain \(convoID == oldID ? "old" : "?") "
                    + "carried=\(carried ?? "nil") pending=\(pending ?? "nil")")
            },
            build: { _ in journal.note("build new") })
        await coordinator.quiesceForTesting()

        // Settle FIRST: it writes the final transcript wholesale and would clobber a
        // notice appended before it. Then both sources, oldest first.
        #expect(journal.lines.suffix(3) == [
            "settle old",
            "drain old carried=stranded pending=final words",
            "build new",
        ])
        #expect(coordinator.carriedSpeechForTesting == nil)
        // And the successor is never seeded with them: no auto-send hours later (F2).
    }

    @Test("deleting a conversation discards its stranded words")
    func deleteDiscardsTheStash() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let doomed = UUID()

        await strandWords("goes with the record", conversation: doomed,
                          journal: journal, in: coordinator)
        let engine = FakeLifecycleEngine("live", journal: journal)
        coordinator.discard(engine, conversationID: doomed)
        await coordinator.quiesceForTesting()

        #expect(coordinator.carriedSpeechForTesting == nil)
        #expect(engine.stopCount == 1)   // stop only — nothing to settle
    }
}

// MARK: - Termination

/// Quit joins the chain rather than racing it, and keeps draining while ops that are
/// already running enqueue more. (G7, review F9 / R7.)
@MainActor
struct EngineLifecycleTerminationTests {
    @Test("termination stops the live engine and settles it from the final read")
    func terminationStopsAndSettles() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("live", journal: journal)

        await coordinator.shutdownForTermination(stopping: engine) {
            journal.note("settle \($0.tag)")
        }

        #expect(journal.lines == ["live stop-begin", "live stop-end", "settle live"])
        #expect(coordinator.isTerminating)
    }

    @Test("termination waits for an in-flight swap's teardown before stopping the live engine")
    func terminationJoinsTheChain() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let dying = FakeLifecycleEngine("dying", journal: journal, blockStop: true)
        let live = FakeLifecycleEngine("live", journal: journal)

        coordinator.reconfigure(
            stopping: dying, conversation: UUID(),
            settle: { _ in }, build: { _, _ in journal.note("build"); return true },
            restart: {})
        await pumpChain()
        #expect(dying.isParkedInStop)

        let quit = Task { @MainActor in
            await coordinator.shutdownForTermination(stopping: live) { _ in
                journal.note("settle live")
            }
            journal.note("quit returned")
        }
        await pumpChain()
        #expect(!journal.lines.contains("live stop-begin"))   // queued behind the swap
        dying.releaseStop()
        await quit.value

        // The swap's teardown finished first, its construction was vetoed by
        // isTerminating, and only then was the live engine stopped.
        #expect(journal.lines == [
            "dying stop-begin", "dying stop-end",
            "live stop-begin", "live stop-end", "settle live", "quit returned",
        ])
        #expect(!journal.lines.contains("build"))
    }

    @Test("termination keeps draining while running ops enqueue further ops")
    func terminationDrainsAGrowingChain() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let live = FakeLifecycleEngine("live", journal: journal)
        let late = FakeLifecycleEngine("late", journal: journal)

        // A settle running DURING the drain enqueues one more op (the shape a
        // mid-flight swap's stop/settle has). Awaiting one stale chain head would
        // return before it ran; the generation loop does not.
        await coordinator.shutdownForTermination(stopping: live) { _ in
            journal.note("settle live")
            coordinator.stop(late) { _ in journal.note("settle late") }
        }

        #expect(journal.lines == [
            "live stop-begin", "live stop-end", "settle live",
            "late stop-begin", "late stop-end", "settle late",
        ])
    }
}

// MARK: - Accepted deltas (spec §E.2)

/// The nine signed-off behaviour deltas in `docs/archive/actor-refactor-spec.md` §E.2, one
/// named case for each that this machine is responsible for. They are pinned so a
/// later "fix" of one is a test failure that has to be argued for rather than a
/// silent behaviour change.
///
/// Four of the nine are not the coordinator's and have no case here, because a test
/// in this file could only fake them: **E.2.2** (the view model's `status`/`micOpen`
/// lag one MainActor drain) and **E.2.3** (chunkier streaming text under coalescing)
/// belong to `ConversationViewModel`/`ViewStatePublisher`; **E.2.5** (an empty
/// `.claudeDelta` no longer fires the transcript sink) to the engine's transcript
/// mutators; **E.2.7** (`noteExternal` lines dropped during the STARTING window) to
/// the engine's event handling. Named here so the ledger stays complete.
@MainActor
struct EngineLifecycleAcceptedDeltaTests {
    // E.2.1 as signed off was "a fast second Stop click stops again instead of
    // toggling; the third starts". natter#43 replaced it (ADR 0015): the second click
    // lands on a "Stopping…" button and is ignored, so the engine is stopped once.
    @Test("E.2.1 (superseded by natter#43) a fast second Stop click is ignored; the next click starts")
    func stopButtonEdge() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: ManualDeadline().sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)

        coordinator.stop(engine) { _ in }
        await pumpChain()
        coordinator.stop(engine) { _ in }
        engine.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(engine.stopCount == 1)
        #expect(engine.startCount == 0)

        coordinator.start { engine }   // next click: the stop is confirmed, the button reads Start
        await coordinator.quiesceForTesting()
        #expect(engine.startCount == 1)
    }

    @Test("E.2.4 a config swap on an engine that failed in the window does not auto-restart")
    func failedEngineIsNotResurrected() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine(
            "e", journal: journal, final: FakeFinalState(diedOnItsOwn: true), blockStop: true)

        coordinator.start { engine }
        await pumpChain()
        // It dies between the gesture and the op; the swap learns that from the final
        // state rather than from the stale mirror.
        coordinator.reconfigure(
            stopping: engine, conversation: UUID(),
            settle: { _ in }, build: { _, _ in journal.note("build"); return true },
            restart: { journal.note("restart") })
        engine.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(journal.lines.contains("build"))
        #expect(!journal.lines.contains("restart"))
    }

    @Test("E.2.6 a conversation switch builds nothing until the old engine has stopped")
    func switchShowsTheSpinnerWindow() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let old = FakeLifecycleEngine("old", journal: journal, blockStop: true)

        coordinator.switchSelection(
            stopping: old, from: UUID(), to: UUID(),
            settle: { _, _ in }, drainUnsentSpeech: { _, _, _ in },
            build: { _ in journal.note("build") })
        await pumpChain()

        // The app has already unpublished the old pair, so this window is the neutral
        // spinner: never the old conversation's turns under the new selection, and
        // never "No Conversation Selected" under a highlighted row.
        #expect(journal.lines == ["old stop-begin"])
        old.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(journal.lines.last == "build")
    }

    @Test("E.2.8 a lifecycle gesture inside the swap window is queued, and reaches the successor")
    func gesturesInsideTheSwapWindow() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let old = FakeLifecycleEngine("old", journal: journal, blockStop: true)
        let new = FakeLifecycleEngine("new", journal: journal)
        let published = Journal()   // stands in for AppModel's published `engine`

        coordinator.reconfigure(
            stopping: old, conversation: UUID(),
            settle: { _ in },
            build: { _, _ in published.note("new"); return true },
            restart: {})
        await pumpChain()
        // A Start pressed in the stop+construct window is NOT lost: it queues, and
        // resolves the engine at op time, so it starts the successor. What E.2.8
        // documents as silently no-opping is the non-lifecycle gestures (sendNow,
        // micPress) that go straight into the dying engine's cleared continuation —
        // those never reach this machine.
        coordinator.start { published.lines.isEmpty ? old : new }
        old.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(new.startCount == 1)
        #expect(old.startCount == 0)
        #expect(journal.lines == ["old stop-begin", "old stop-end", "new start"])
    }

    @Test("E.2.9 rapid gestures converge on the last one; intermediate states may be skipped")
    func rapidGesturesConvergeOnTheLast() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>()
        let engine = FakeLifecycleEngine("e", journal: journal)

        // Start immediately followed by Stop, in one MainActor stretch: the pipeline
        // never starts at all. That is the accepted delta, not a lost gesture.
        coordinator.start { engine }
        coordinator.stop(engine) { _ in }
        await coordinator.quiesceForTesting()

        #expect(engine.startCount == 0)
        #expect(journal.lines == ["e stop-begin", "e stop-end"])
        #expect(!coordinator.runIntentForTesting)
    }
}

// MARK: - Stop acknowledgement (natter#43)

/// A deadline the test fires by hand, standing in for the coordinator's `Task.sleep`.
/// Every racer that is waiting when `fire()` is called wakes.
@MainActor
final class ManualDeadline {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var requested: [Duration] = []

    func wait(_ duration: Duration) async {
        requested.append(duration)
        await withCheckedContinuation { waiters.append($0) }
    }

    func fire() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    nonisolated var sleep: @Sendable (Duration) async -> Void {
        { [self] duration in await self.wait(duration) }
    }
}

/// The Stop gesture is acknowledged in the same MainActor stretch as the tap, not
/// when the engine's teardown returns; a repeat tap in that window does nothing; a
/// teardown that never returns is shown as stopped after the deadline and recorded.
/// The fake engine parks inside `stop()` for as long as a test likes — the window
/// the button used to look dead in.
@MainActor
struct EngineLifecycleStopPhaseTests {
    @Test("a Stop gesture reads as stopping before it returns, and clears when the engine's stop returns")
    func stoppingIsSynchronous() async {
        let journal = Journal()
        let deadline = ManualDeadline()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: deadline.sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)
        var phases: [StopPhase] = []
        coordinator.onStopPhaseChange = { phases.append($0) }

        coordinator.stop(engine) { journal.note("settle \($0.tag)") }
        // No await between the gesture and this read: the acknowledgement does not
        // wait for the chain, the engine's actor or a snapshot drain.
        #expect(coordinator.stopPhase == .stopping)
        #expect(phases == [.stopping])

        await pumpChain()
        #expect(engine.isParkedInStop)
        #expect(coordinator.stopPhase == .stopping)   // still unconfirmed while parked

        engine.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(coordinator.stopPhase == .none)
        #expect(phases == [.stopping, .none])
        #expect(journal.lines == ["e stop-begin", "e stop-end", "settle e"])
    }

    @Test("repeated Stop taps while a stop is unconfirmed stop the engine once")
    func repeatTapsAreIgnored() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: ManualDeadline().sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)
        var settles = 0

        coordinator.stop(engine) { _ in settles += 1 }
        coordinator.stop(engine) { _ in settles += 1 }   // same stretch as the first
        await pumpChain()
        coordinator.stop(engine) { _ in settles += 1 }   // while parked in stop()
        coordinator.stop(engine) { _ in settles += 1 }
        engine.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(engine.stopCount == 1)
        #expect(settles == 1)
        #expect(coordinator.stopPhase == .none)
    }

    @Test("a Stop after a Start in the stopping window is a real gesture and goes through")
    func stopAfterStartIsHonoured() async {
        let journal = Journal()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: ManualDeadline().sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)

        coordinator.stop(engine) { _ in }
        await pumpChain()
        // The UI disables the button in this window; the coordinator must still keep
        // last-gesture semantics for any caller that is not the button.
        coordinator.start { engine }
        coordinator.stop(engine) { _ in }
        engine.releaseStop()
        await coordinator.quiesceForTesting()

        #expect(engine.stopCount == 2)
        #expect(engine.startCount == 0)   // the Stop was last: the queued start skips
        #expect(!coordinator.runIntentForTesting)
        #expect(coordinator.stopPhase == .none)
    }

    @Test("a teardown that outlives the deadline is shown as stopped and recorded once")
    func hungTeardownTimesOut() async {
        let journal = Journal()
        let deadline = ManualDeadline()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(
            stopDeadline: .seconds(3), sleep: deadline.sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)
        var timeouts: [Duration] = []
        coordinator.onStopTimedOut = { timeouts.append($0) }

        coordinator.stop(engine) { journal.note("settle \($0.tag)") }
        await pumpChain()
        #expect(deadline.requested == [.seconds(3)])

        deadline.fire()               // the engine is still parked in stop()
        await pumpChain()
        #expect(engine.isParkedInStop)
        #expect(coordinator.stopPhase == .timedOut)
        #expect(timeouts == [.seconds(3)])
        #expect(journal.lines == ["e stop-begin"])   // nothing settled from a guess

        // The op was never abandoned: when the teardown finally returns, it settles
        // and the override goes, without a second timeout record.
        engine.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(journal.lines == ["e stop-begin", "e stop-end", "settle e"])
        #expect(coordinator.stopPhase == .none)
        #expect(timeouts.count == 1)
    }

    @Test("a stop confirmed before its deadline is never reported as timed out")
    func confirmedStopIgnoresItsDeadline() async {
        let deadline = ManualDeadline()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: deadline.sleep)
        let engine = FakeLifecycleEngine("e", journal: Journal())
        var timeouts = 0
        coordinator.onStopTimedOut = { _ in timeouts += 1 }

        coordinator.stop(engine) { _ in }
        await coordinator.quiesceForTesting()
        #expect(coordinator.stopPhase == .none)

        deadline.fire()
        await pumpChain()
        #expect(coordinator.stopPhase == .none)
        #expect(timeouts == 0)
    }

    @Test("a Start after a timed-out stop clears the override and still waits for the stop")
    func startAfterTimeoutQueuesBehindTheStop() async {
        let journal = Journal()
        let deadline = ManualDeadline()
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: deadline.sleep)
        let engine = FakeLifecycleEngine("e", journal: journal, blockStop: true)

        coordinator.stop(engine) { _ in }
        await pumpChain()
        deadline.fire()
        await pumpChain()
        #expect(coordinator.stopPhase == .timedOut)

        coordinator.start { engine }
        #expect(coordinator.stopPhase == .none)
        await pumpChain()
        #expect(engine.startCount == 0)   // FIFO: never starts over a wedged teardown

        engine.releaseStop()
        await coordinator.quiesceForTesting()
        #expect(journal.lines == ["e stop-begin", "e stop-end", "e start"])
        #expect(coordinator.stopPhase == .none)
    }

    @Test("a Stop with no engine to stop is not acknowledged as stopping")
    func stopWithoutAnEngineStaysNone() {
        let coordinator = EngineLifecycleCoordinator<FakeLifecycleEngine>(sleep: ManualDeadline().sleep)
        coordinator.stop(nil) { _ in }
        #expect(coordinator.stopPhase == .none)
        #expect(!coordinator.runIntentForTesting)
    }
}
