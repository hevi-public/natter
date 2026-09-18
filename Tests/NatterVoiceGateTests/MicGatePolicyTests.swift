import Foundation
import Testing
@testable import NatterVoiceGate

/// Coverage for PR 3.5's move: the open/pushToTalk/toggle mode gating table,
/// mute-tail expiry, and the `answerExpected` no-tail rule. All pure, no
/// clock needed — every reducer takes `now` explicitly.
struct MicGatePolicyTests {
    static let epoch = Date(timeIntervalSinceReferenceDate: 2_000_000)

    // MARK: refresh — the gating table

    @Test("armed and not muted opens the gate")
    func refreshArmedNotMuted() {
        var policy = MicGatePolicy()
        let actions = policy.refresh(pausesMicWhileSpeaking: false, speaking: false, now: Self.epoch)
        #expect(actions == [.setGate(open: true)])
    }

    @Test("disarmed (gated mode, not pressed) closes the gate even with barge-in full")
    func refreshDisarmed() {
        var policy = MicGatePolicy()
        policy.micArmed = false
        let actions = policy.refresh(pausesMicWhileSpeaking: false, speaking: false, now: Self.epoch)
        #expect(actions == [.setGate(open: false)])
    }

    @Test("barge-in off while speaking mutes the gate and logs the transition")
    func refreshMutesWhileSpeaking() {
        var policy = MicGatePolicy()
        let actions = policy.refresh(pausesMicWhileSpeaking: true, speaking: true, now: Self.epoch)
        #expect(actions == [
            .log("mic MUTED (barge-in off, audio playing)"),
            .setGate(open: false),
        ])
        #expect(policy.speechMuted)
    }

    @Test("with no tail deadline armed, speaking stopping unmutes immediately")
    func refreshUnmutesImmediatelyWithNoTailArmed() {
        var policy = MicGatePolicy()
        _ = policy.refresh(pausesMicWhileSpeaking: true, speaking: true, now: Self.epoch)  // mutes
        // Nothing called `noteSpokenEnd`, so speechMuteUntil is still
        // .distantPast — `speaking` alone drove the mute, and it drops the
        // instant `speaking` does.
        let actions = policy.refresh(pausesMicWhileSpeaking: true, speaking: false, now: Self.epoch)
        #expect(actions.contains(.log("mic unmuted (audio over)")))
        #expect(actions.contains(.setGate(open: true)))
    }

    @Test("no transition log when the muted state does not change")
    func refreshNoLogWhenUnchanged() {
        var policy = MicGatePolicy()
        let actions = policy.refresh(pausesMicWhileSpeaking: false, speaking: false, now: Self.epoch)
        #expect(actions == [.setGate(open: true)])  // no .log — starts unmuted, stays unmuted
    }

    // MARK: openMic / closeMic — the mode gating table

    @Test("openMic arms a disarmed gate and logs the mode label")
    func openMicArms() {
        var policy = MicGatePolicy()
        policy.micArmed = false
        let actions = policy.openMic(micModeLabel: "pushToTalk")
        #expect(actions == [.log("mic OPEN (pushToTalk)")])
        #expect(policy.micArmed)
    }

    @Test("openMic on an already-armed gate is a no-op")
    func openMicNoOpWhenArmed() {
        var policy = MicGatePolicy()
        #expect(policy.openMic(micModeLabel: "open") == nil)
    }

    @Test("closeMic disarms an armed gate and logs")
    func closeMicDisarms() {
        var policy = MicGatePolicy()
        let actions = policy.closeMic()
        #expect(actions == [.log("mic CLOSED — waiting for the recognizer tail, then send")])
        #expect(!policy.micArmed)
    }

    @Test("closeMic on an already-disarmed gate is a no-op")
    func closeMicNoOpWhenDisarmed() {
        var policy = MicGatePolicy()
        policy.micArmed = false
        #expect(policy.closeMic() == nil)
    }

    // MARK: noteSpokenEnd — mute-tail expiry and the answerExpected no-tail rule

    @Test("a completed sentence arms the mute tail speechMuteTailSeconds out")
    func noteSpokenEndArmsTail() {
        var policy = MicGatePolicy()
        policy.noteSpokenEnd(cancelled: false, answerExpected: false, now: Self.epoch)
        #expect(policy.speechMuteUntil == Self.epoch.addingTimeInterval(MicGatePolicy.speechMuteTailSeconds))
    }

    @Test("the mute tail actually expires: refresh unmutes once now passes the deadline")
    func muteTailExpiresUnderManualClock() {
        var policy = MicGatePolicy()
        policy.noteSpokenEnd(cancelled: false, answerExpected: false, now: Self.epoch)
        let stillMuted = policy.refresh(
            pausesMicWhileSpeaking: true, speaking: false,
            now: Self.epoch.addingTimeInterval(MicGatePolicy.speechMuteTailSeconds - 0.01))
        #expect(stillMuted.contains(.setGate(open: false)))
        let afterExpiry = policy.refresh(
            pausesMicWhileSpeaking: true, speaking: false,
            now: Self.epoch.addingTimeInterval(MicGatePolicy.speechMuteTailSeconds + 0.01))
        #expect(afterExpiry.contains(.setGate(open: true)))
    }

    @Test("answerExpected skips the tail entirely — the question is the cue to answer")
    func noteSpokenEndAnswerExpectedSkipsTail() {
        var policy = MicGatePolicy()
        policy.speechMuteUntil = Self.epoch.addingTimeInterval(10)  // pretend a tail was armed
        policy.noteSpokenEnd(cancelled: false, answerExpected: true, now: Self.epoch)
        #expect(policy.speechMuteUntil == .distantPast)
    }

    @Test("a cancelled sentence never re-arms or clears the tail")
    func noteSpokenEndCancelledIsNoOp() {
        var policy = MicGatePolicy()
        let before = Self.epoch.addingTimeInterval(5)
        policy.speechMuteUntil = before
        policy.noteSpokenEnd(cancelled: true, answerExpected: false, now: Self.epoch)
        #expect(policy.speechMuteUntil == before)
        policy.noteSpokenEnd(cancelled: true, answerExpected: true, now: Self.epoch)
        #expect(policy.speechMuteUntil == before)
    }
}
