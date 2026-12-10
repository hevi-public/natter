import Foundation
import NatterClient
import NatterProtocol
import NatterSupport
import NatterTestSupport
import Testing

/// ADR 0021 part B, security checklist row 6: once `<say>` lets the agent speak
/// words the chat bubble does not show, "allow it" among them, while an ask is
/// parked, what keeps those words from answering the ask is a guard that does not
/// look at what is spoken. A narration reaches the speaker the way any reply text
/// does, as a `.reply` sentence (`VoiceClient.replyText` speaks reply text
/// `as: .reply`; which words reach it is part A's filter), so a reply sentence is
/// what is driven here, through a `VoiceClient` with one ask parked.
///
/// The guard has three parts that apply to a sentence of any type, and this test
/// checks each against a reply:
/// - `speaking`, which `spokenStart(id:)` sets for every sentence: a final heard while
///   it is true is not an answer (`approvalAnswer`'s `!speaking`);
/// - the mute tail (`MicGatePolicy.speechMuteTailSeconds`, 0.4 s), which keeps the
///   mic gate shut after a sentence when barge-in is off. Only an approval
///   announcement, the one utterance the user is meant to answer the instant it
///   stops, gets none (`spokenEnd`'s `answerExpected`). The tail is a property of
///   the gate: `transcript` does not read the gate, so it is observed as `micOpen`;
/// - the echo cooldown (`spokenEnd`, 2 s), which drops what the recognizer hands
///   back for the sentence's own voice. It is only armed without echo cancellation,
///   and it is what refuses a final fed in after the sentence has ended.
///
/// Scope, stated so that the title is not read as more than it is. This is barge-in
/// off, without echo cancellation (`aecActive` is false until an audio backend says
/// otherwise). With echo cancellation active there is no cooldown, and a final that
/// arrives after a reply sentence has ended is taken as an answer in every barge-in
/// mode (a scratch test on 2026-10-10 fed `transcript` a "yes" right after
/// `spokenEnd(type: .reply)`; not kept). With barge-in off the sentence's own voice
/// never reaches the recognizer, so that is a property of feeding the client
/// directly; with full or speech-only, which includes the default, it takes echo
/// residue that comes back as a final after the sentence has ended, and whether it
/// ever does was not measured. Only an announcement opens an echo window
/// (`AnnouncementEcho`), and it refuses the announcement's own words, "allow it"
/// among them, and not "yes" or "go ahead". A plain reply sentence has always
/// behaved this way; it is written down in NatterClient's README, and it is not
/// pinned here because it is not a property to keep.
///
/// The announcement's own case, through the whole engine, is
/// `NatterCompositionTests/AnnouncementEchoNeverAnswersTests`. The server's half
/// (the audio lease, `capturedWhileSpeaking`) is
/// `NatterCompositionTests/SpokenAnswerAuthorityTests`, and is not driven here.
struct ReplySpeechNeverAnswersTests {
    private static let t0 = Date(timeIntervalSince1970: 1_000_000)
    private static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    private static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    /// A client with barge-in off, the mode that holds the mic gate shut while reply
    /// audio plays and for a tail after it, and one ask parked.
    private func clientWithAParkedAsk(_ clock: ManualClock) -> VoiceClient {
        let client = VoiceClient(
            config: ClientAudioConfig(bargeIn: .off), clock: clock,
            cues: RecordingCuePlayer(now: { clock.now }))
        client.receive(ServerEnvelope(
            seq: Seq(rawValue: 1), conversationID: Self.conversationID, at: clock.now,
            body: .approvalRequested(ApprovalRequest(
                id: ApprovalID(rawValue: "req-1"), conversationID: Self.conversationID,
                exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "a shell command",
                summary: "rm -rf build", rawArgument: "rm -rf build", rawArgumentIsStructured: false,
                spokenAnnouncement: "Run a shell command: rm. Allow it?", askedAt: clock.now))))
        return client
    }

    /// An ask is parked, so the agent's turn is in progress.
    private var turn: TurnFacts {
        TurnFacts(
            inTurn: true, sentenceCount: 1, audioFinishedCount: 0,
            endOfSpeechCuePending: true, startedAt: Self.t0)
    }

    private func answers(_ effects: [ClientEffect]) -> [ClientEffect] {
        effects.filter { if case .approvalAnswer = $0 { true } else { false } }
    }

    @Test("a yes in a spoken reply sentence cannot answer a parked ask: not while it plays, not in the mute tail and echo cooldown after it (barge-in off, no echo cancellation)",
          .tags(.security))
    func replySpeechNeverAnswersAnAsk() throws {
        #expect(ApprovalVoiceAnswer.parse("allow it") == .yes,
                "the words must be ones the parser accepts, or this tests nothing")
        let clock = ManualClock(now: Self.t0)
        let client = clientWithAParkedAsk(clock)
        #expect(client.hasPendingApprovals)

        // A reply sentence, a `<say>` narration among them, starts to play, and says "allow it".
        let sentence = SpeechID()
        _ = client.spokenStart(id: sentence)
        #expect(client.isSpeaking)
        #expect(!client.micOpen, "barge-in off: the mic gate is shut while reply audio plays")
        let whilePlaying = client.transcript(text: "allow it", isFinal: true, facts: turn)
        #expect(answers(whilePlaying).isEmpty, "a yes heard while a reply sentence plays answered the ask")

        // It ends. Only an announcement gets no mute tail, so after a reply the gate stays
        // shut, and a final the recognizer hands back for the sentence's own voice is dropped.
        _ = client.spokenEnd(id: sentence, cancelled: false, type: .reply, facts: turn)
        #expect(!client.isSpeaking)
        #expect(!client.micOpen, "the mic gate stays shut for the mute tail after a reply sentence")
        let inTheTail = client.transcript(text: "allow it", isFinal: true, facts: turn)
        #expect(answers(inTheTail).isEmpty, "a yes heard in the tail after a reply sentence answered the ask")

        // The tail is 0.4 s and the gate opens by itself once it has run out; the echo
        // cooldown, 2 s, is still in force.
        clock.advance(by: 0.5)
        _ = client.refreshMicGate()
        #expect(client.micOpen, "the mute tail decays by itself")
        let inTheCooldown = client.transcript(text: "allow it", isFinal: true, facts: turn)
        #expect(answers(inTheCooldown).isEmpty, "a yes heard in the echo cooldown answered the ask")

        // Once both have run out, the same words from a person answer it: the refusals above
        // are not a client that cannot answer at all.
        clock.advance(by: 1.6)
        let late = client.transcript(text: "allow it", isFinal: true, facts: turn)
        let answered = try #require(answers(late).first, "after the tail and the cooldown a yes must answer")
        guard case .approvalAnswer(let requestID, let decision, let via) = answered else {
            Issue.record("not an approval answer: \(answered)")
            return
        }
        #expect(requestID == "req-1")
        #expect(decision == ApprovalVoiceAnswer.yes.decision)
        #expect(via == .voice, "a spoken answer is sent as one, so that the server's lease and speaking checks apply")
    }
}
