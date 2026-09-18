import AVFoundation
import Foundation
import NatterSpeech
import NatterSupport
import Synchronization
import Testing

/// What natter#49's fourth commit is about: a sentence the audio graph purged
/// mid-reply (`PlaybackOutcome.dropped`) must not be reported as spoken, and
/// must be replayed once — while a sentence the USER cancelled must behave
/// exactly as it always has, with no replay at all
/// (`docs/invariants/INV-EPOCH-double-check.md`).
///
/// The pipeline is driven whole: a real `SpeechPipeline`, a `NullSynthesizer`
/// with its latency turned off, and a `play` closure that returns a scripted
/// outcome per attempt. Nothing here imports `NatterAudio` — which is the point
/// of the module boundary these two new closures were shaped around.
struct SpeechPipelineDropReplayTests {
    /// Everything one run of a single sentence produced.
    private struct Run: Sendable {
        /// How many times `play` was called for the sentence: 1 means no
        /// replay, 2 means exactly one.
        var plays = 0
        /// The `cancelled` flag of each `onSpokenEnd` — false is "the user
        /// heard it".
        var spokenEnds: [Bool] = []
        /// The `wasReplay` flag of each `onPlaybackDropped`, in order.
        var drops: [Bool] = []
        /// How many times the caller's graph-readiness closure was consulted.
        var readyCalls = 0
        /// The `afterDrops` of each `onReplayDisabled` — the circuit breaker
        /// tripping. At most one entry, ever.
        var trips: [Int] = []
    }

    /// Runs one sentence through a real pipeline.
    ///
    /// - Parameters:
    ///   - outcomes: what the Nth `play` call returns (the last entry repeats).
    ///   - ready: what the caller's bounded wait-for-the-graph answers.
    ///   - sentences: how many sentences to push through, one after another.
    ///   - bumpEpochOnPlay: the index of the `play` call that bumps the epoch
    ///     before returning — a barge-in landing mid-sentence.
    ///
    /// `outcomes` is indexed by the GLOBAL `play` count, not per sentence, so a
    /// multi-sentence script reads as the sequence of playbacks the backend
    /// performs.
    private func drive(
        outcomes: [PlaybackOutcome],
        ready: Bool = true,
        sentences: Int = 1,
        bumpEpochOnPlay: Int? = nil
    ) async -> Run {
        let epoch = Epoch()
        let state = Mutex(Run())
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let (ends, endBuilder) = AsyncStream<Void>.makeStream()

        let (pipeline, tasks) = SpeechPipeline.start(
            synthesizer: NullSynthesizer(secondsPerWord: 0, silentDuration: 0.01),
            epoch: epoch,
            playbackFormat: format,
            // The wav the synthesizer wrote is real, but decoding it is not what
            // is under test here: a fixed 10 ms buffer keeps every run identical.
            convert: { _, format in
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
                buffer.frameLength = 480
                return buffer
            },
            play: { _, isCurrent in
                let index = state.withLock { run -> Int in
                    run.plays += 1
                    return run.plays - 1
                }
                if bumpEpochOnPlay == index { _ = epoch.bump() }
                // Every real backend reads the epoch inside its wait loop; the
                // fake reads it too so a scripted `.interrupted` cannot pass
                // while the epoch is in fact still current.
                if !isCurrent() { return .interrupted }
                return outcomes[min(index, outcomes.count - 1)]
            },
            onSpokenStart: {},
            onSpokenEnd: { cancelled, _ in
                state.withLock { $0.spokenEnds.append(cancelled) }
                endBuilder.yield(())
            },
            onPlaybackDropped: { wasReplay in
                state.withLock { $0.drops.append(wasReplay) }
            },
            awaitPlaybackReady: {
                state.withLock { $0.readyCalls += 1 }
                return ready
            },
            onReplayDisabled: { afterDrops in
                state.withLock { $0.trips.append(afterDrops) }
            })

        for index in 0..<sentences {
            pipeline.enqueue(
                SpeechRequest(
                    text: "sentence \(index)", type: .reply, voice: nil,
                    epoch: epoch.current()))
        }
        var iterator = ends.makeAsyncIterator()
        for _ in 0..<sentences { await iterator.next() }
        pipeline.finish()
        for task in tasks { task.cancel() }
        return state.withLock { $0 }
    }

    @Test("a sentence the graph dropped is replayed once and then counts as heard")
    func droppedSentenceIsReplayedOnce() async {
        let run = await drive(outcomes: [.dropped, .playedThrough])
        #expect(run.plays == 2, "the same buffer is played again — we still hold it")
        #expect(run.spokenEnds == [false], "one sentence, one spokenEnd, and the user did hear it")
        #expect(run.drops == [false], "the first drop is reported; the replay rescued it")
        #expect(run.readyCalls == 1)
    }

    @Test("a sentence dropped twice is reported as not heard, and is not replayed a third time")
    func twiceDroppedSentenceIsReportedUnheard() async {
        let run = await drive(outcomes: [.dropped, .dropped])
        #expect(run.plays == 2, "one replay, never two — a reply must not stutter forever")
        #expect(run.spokenEnds == [true],
                "`cancelled` is the existing vocabulary for 'the user did not hear this to completion'")
        #expect(run.drops == [false, true], "both drops are evidence; the second says the sentence is lost")
    }

    @Test("a dropped sentence is abandoned when the graph never comes back")
    func dropWithoutAGraphIsNotReplayed() async {
        let run = await drive(outcomes: [.dropped], ready: false)
        #expect(run.plays == 1, "replaying into a graph that is still dead only costs another silent sentence")
        #expect(run.spokenEnds == [true])
        #expect(run.drops == [false])
        #expect(run.readyCalls == 1)
    }

    @Test("a barge-in mid-sentence is never replayed — it would restart the sentence the user just cancelled")
    func interruptedSentenceIsNotReplayed() async {
        // INV-EPOCH-double-check: the audited race. `.interrupted` and
        // `.dropped` differ by exactly one thing — whether the epoch moved —
        // and only one of them may be replayed.
        let run = await drive(outcomes: [.interrupted], bumpEpochOnPlay: 0)
        #expect(run.plays == 1)
        #expect(run.spokenEnds == [true], "unchanged from before natter#49: a barged-in sentence is cancelled")
        #expect(run.drops.isEmpty, "a barge-in is not evidence against the audio graph")
        #expect(run.readyCalls == 0, "nothing waits for a graph that was never at fault")
    }

    @Test("a drop whose epoch has already moved is reported as a cancellation, not as a drop")
    func dropRacingABargeInIsNotEvidence() async {
        // A barge-in stops the player, which purges the scheduled buffer —
        // indistinguishable from the route-change purge from inside `play`. The
        // epoch is what tells them apart, and it is checked before the drop is
        // reported, so a healthy graph is never blamed for a cancellation.
        let run = await drive(outcomes: [.dropped, .playedThrough], bumpEpochOnPlay: 0)
        #expect(run.plays == 1)
        #expect(run.spokenEnds == [true])
        #expect(run.drops.isEmpty)
        #expect(run.readyCalls == 0)
    }

    @Test("an ordinary sentence is untouched: one play, no drop report, no readiness wait")
    func playedThroughIsUnchanged() async {
        let run = await drive(outcomes: [.playedThrough])
        #expect(run.plays == 1)
        #expect(run.spokenEnds == [false])
        #expect(run.drops.isEmpty)
        #expect(run.readyCalls == 0)
    }

    // MARK: the replay circuit breaker

    @Test("three sentences lost in a row stop the replaying, and the fourth is reported without one")
    func threeConsecutiveDropsOpenTheBreaker() async {
        // The failure mode the breaker exists for: if `.dataPlayedBack` never
        // arrives on a machine, EVERY sentence reads as dropped and the session
        // speaks everything twice — worse than the bug being fixed. Nothing
        // headless can rule that out (only the `needsAudio`
        // `aRealBufferPlaysThrough` can), so the detector degrades instead.
        let run = await drive(outcomes: [.dropped], sentences: 4)
        #expect(run.trips == [SpeechPipeline.consecutiveDropsBeforeReplayDisabled],
                "announced once, with the count that opened it — never silently")
        #expect(run.plays == 7, "three sentences replayed once each, then the fourth played once and left alone")
        #expect(run.spokenEnds == [true, true, true, true], "every one of them is still reported unheard")
        #expect(run.drops == [false, true, false, true, false, true, false],
                "the trace stays truthful after the trip: only the replay stops, not the reporting")
        #expect(run.readyCalls == 3, "the fourth sentence does not even wait for the graph")
    }

    @Test("a sentence that plays through restores the replay budget")
    func aPlayedThroughSentenceResetsTheCount() async {
        // Two lost, then one heard, then three lost. If the count did not reset
        // the breaker would open on the fifth sentence; it opens on the sixth.
        let run = await drive(
            outcomes: [
                .dropped, .dropped,      // sentence 1: lost
                .dropped, .dropped,      // sentence 2: lost
                .playedThrough,          // sentence 3: heard — the detector was right
                .dropped, .dropped,      // sentence 4: lost
                .dropped, .dropped,      // sentence 5: lost
                .dropped, .dropped,      // sentence 6: lost, and the breaker opens
            ],
            sentences: 6)
        #expect(run.trips == [3])
        #expect(run.plays == 11, "every dropped sentence up to and including the sixth was still replayed")
        #expect(run.spokenEnds == [true, true, false, true, true, true])
    }

    @Test("the breaker is announced exactly once, however many sentences are lost after it")
    func theTripIsRecordedOnce() async {
        let run = await drive(outcomes: [.dropped], sentences: 6)
        #expect(run.trips == [3], "a second announcement would be noise on the one line that explains the rest")
        #expect(run.plays == 9, "three replays, then nothing but single plays")
        #expect(run.drops.count == 9, "drops keep being reported — the breaker distrusts the detector, not the trace")
    }
}
