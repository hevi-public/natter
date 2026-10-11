import Foundation
import NatterClient
import NatterSupport
import NatterTestSupport
import Testing

/// `VoiceClient.replyText` / `replyFlush` / `replyDiscard` with the spoken-reply
/// filter in front of the sentence chunker (ADR 0021 decisions 2, 3, 5, 6).
///
/// The client here has no speech pipeline, so what it reports is how many
/// sentences it queued — the count `VoiceSession` adds to `turnSentenceCount`. What
/// text those sentences were is `VoiceSessionReplyFilterTests`, which runs the
/// real pipeline against a recording synthesizer.
struct VoiceClientReplyFilterTests {
    private func client() -> VoiceClient {
        VoiceClient(config: ClientAudioConfig(), clock: ManualClock(), cues: RecordingCuePlayer())
    }

    /// The sentences queued by feeding `deltas` and then ending the block.
    private func queued(_ deltas: [String], on client: VoiceClient? = nil) -> Int {
        let client = client ?? self.client()
        let fed = deltas.reduce(0) { $0 + client.replyText($1, epoch: 0).queued }
        return fed + client.replyFlush(epoch: 0).queued
    }

    @Test("a fenced code block in a reply queues no sentence for its lines")
    func fenceIsNotQueued() {
        #expect(queued(["Here you go:\n```swift\nlet x = 1\nprint(x)\n```\nThat is all.\n"]) == 2)
    }

    @Test("and neither does one that arrives in pieces")
    func fenceInPiecesIsNotQueued() {
        #expect(queued(["Here you go:\n``", "`swift\nlet x", " = 1\n", "```\nThat is", " all.\n"]) == 2)
    }

    @Test("a table is not queued either")
    func tableIsNotQueued() {
        #expect(queued(["Totals:\n| a | b |\n|---|---|\n| 1 | 2 |\nThat is all.\n"]) == 2)
    }

    @Test("narration after a fence is queued, and is one sentence")
    func sayIsQueued() {
        #expect(queued(["```\nx\n```\n<say>This does a thing.</say>\n"]) == 1)
    }

    @Test("plain prose queues what it did before the filter: a sentence per terminator, the rest at the block end")
    func proseIsUnchanged() {
        let client = client()
        #expect(client.replyText("One. Two. Thr", epoch: 0).queued == 2)
        #expect(client.replyText("ee", epoch: 0).queued == 0)
        #expect(client.replyFlush(epoch: 0).queued == 1)
        #expect(client.replyFlush(epoch: 0).queued == 0)
    }

    @Test("a fence left open at the end of the block queues nothing, and the next block is not inside it")
    func unclosedFenceAtBlockEnd() {
        let client = client()
        #expect(queued(["Before.\n```\ncode that never ends\n"], on: client) == 1)
        #expect(queued(["After.\n"], on: client) == 1)
    }

    @Test("narration left open at the end of the block is queued")
    func unclosedSayAtBlockEnd() {
        let client = client()
        #expect(client.replyText("<say>All good", epoch: 0).queued == 0)
        #expect(client.replyFlush(epoch: 0).queued == 1)
    }

    @Test("what the filter held back at the block end is cut into sentences before the remainder is queued")
    func flushedTextIsChunked() {
        let client = client()
        // A line that opens like a table is held until the next line shows it is not
        // one; the block ends first, and two sentences come out of the filter at once.
        #expect(client.replyText("| first. second.", epoch: 0).queued == 0)
        #expect(client.replyFlush(epoch: 0).queued == 2)
    }

    @Test("a discarded reply takes its open fence with it")
    func discardForgetsTheFence() {
        let client = client()
        #expect(client.replyText("```\nlet x\n", epoch: 0).queued == 0)
        client.replyDiscard()
        #expect(client.replyText("Plain.\n", epoch: 0).queued == 1)
    }

    @Test("so does a barge-in")
    func interruptForgetsTheFence() {
        let client = client()
        #expect(client.replyText("```\nlet x\n", epoch: 0).queued == 0)
        _ = client.interruptPlayback()
        #expect(client.replyText("Plain.\n", epoch: 0).queued == 1)
    }

    @Test("so does a stop")
    func resetForgetsTheFence() {
        let client = client()
        #expect(client.replyText("```\nlet x\n", epoch: 0).queued == 0)
        client.reset()
        #expect(client.replyText("Plain.\n", epoch: 0).queued == 1)
    }
}
