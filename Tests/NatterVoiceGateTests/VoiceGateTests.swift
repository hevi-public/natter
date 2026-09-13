import Foundation
import Testing
@testable import NatterVoiceGate

/// Pure numeric coverage for PR 3.3's move: `percentile`,
/// `recalibrateVoiceThreshold` (the >=60 samples rule, geometric mean,
/// `energyInformative` flip), `currentVoiceThreshold`'s mode selection, the
/// endpoint arbiter's four text-idle x voice-quiet/overruled combinations,
/// the gated-flush decision's four reasons, and `ingest`'s energy trip. No
/// clock needed: every reducer takes `now` explicitly.
struct VoiceGateTests {
    static let epoch = Date(timeIntervalSinceReferenceDate: 1_000_000)

    // MARK: percentile

    @Test("percentile of an empty array is 0")
    func percentileEmpty() {
        #expect(VoiceGate.percentile([], 0.5) == 0)
    }

    @Test("percentile picks the value at the fractional index")
    func percentileBasic() {
        let sorted: [Float] = [1, 2, 3, 4, 5]
        #expect(VoiceGate.percentile(sorted, 0.5) == 3)
        #expect(VoiceGate.percentile(sorted, 0.0) == 1)
        #expect(VoiceGate.percentile(sorted, 0.95) == 5)
    }

    // MARK: fmt4

    @Test("fmt4 formats to four decimal places")
    func fmt4() {
        #expect(VoiceGate.fmt4(0.0012345) == "0.0012")
    }

    // MARK: recalibrateVoiceThreshold

    @Test("recalibration does nothing below 60 speech samples")
    func recalibrateBelowThreshold() {
        var gate = VoiceGate()
        gate.speechLevels = Array(repeating: Float(0.05), count: 59)
        #expect(gate.recalibrateVoiceThreshold() == nil)
        #expect(gate.calibratedThreshold == nil)
    }

    @Test("informative speech (median well above the floor) calibrates a geometric-mean threshold")
    func recalibrateInformative() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.04), count: 60)
        let line = gate.recalibrateVoiceThreshold()
        #expect(gate.energyInformative)
        let expectedThreshold: Float = max((0.01 * 0.04 as Float).squareRoot(), 0.01 * 1.5)
        #expect(gate.calibratedThreshold == expectedThreshold)
        #expect(line == "CALIBRATE thr=\(VoiceGate.fmt4(expectedThreshold)) floor=\(VoiceGate.fmt4(0.01)) speechMedian=\(VoiceGate.fmt4(0.04)) n=60")
    }

    @Test("speech indistinguishable from the floor flips energyInformative false and clears the threshold")
    func recalibrateUninformative() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.011), count: 60)  // not > floor * 2
        let line = gate.recalibrateVoiceThreshold()
        #expect(!gate.energyInformative)
        #expect(gate.calibratedThreshold == nil)
        #expect(line == "CALIBRATE energy uninformative (speechMedian=\(VoiceGate.fmt4(0.011)) floor=\(VoiceGate.fmt4(0.01))) — text-idle endpointing only")
    }

    @Test("a repeated uninformative calibration logs only on the flip, not every call")
    func recalibrateUninformativeLogsOnlyOnFlip() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.011), count: 60)
        _ = gate.recalibrateVoiceThreshold()
        let secondLine = gate.recalibrateVoiceThreshold()
        #expect(secondLine == nil)
    }

    @Test("a small threshold change (within 25%) does not re-log")
    func recalibrateSmallChangeNoLog() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.04), count: 60)
        _ = gate.recalibrateVoiceThreshold()
        // Nudge the median very slightly — still informative, threshold barely moves.
        gate.speechLevels = Array(repeating: Float(0.041), count: 60)
        let line = gate.recalibrateVoiceThreshold()
        #expect(line == nil)
    }

    // MARK: currentVoiceThreshold / thresholdMode

    @Test("threshold mode is legacy before enough speech is sampled")
    func thresholdModeLegacy() {
        let gate = VoiceGate()
        #expect(gate.thresholdMode() == "leg")
        #expect(gate.currentVoiceThreshold() == max(gate.noiseFloor * 3, 0.004))
    }

    @Test("threshold mode is calibrated once a threshold has been derived")
    func thresholdModeCalibrated() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.04), count: 60)
        _ = gate.recalibrateVoiceThreshold()
        #expect(gate.thresholdMode() == "cal")
        #expect(gate.currentVoiceThreshold() == gate.calibratedThreshold)
    }

    @Test("threshold mode is off once energy is declared uninformative")
    func thresholdModeOff() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.01
        gate.speechLevels = Array(repeating: Float(0.011), count: 60)
        _ = gate.recalibrateVoiceThreshold()
        #expect(gate.thresholdMode() == "off")
    }

    // MARK: ingest

    @Test("a quiet buffer while not speaking drifts the noise floor down and does not trip")
    func ingestQuietBuffer() {
        var gate = VoiceGate()
        let outcome = gate.ingest(level: 0.001, now: Self.epoch, speaking: false, energyInterruptAllowed: false)
        #expect(outcome == .none)
        #expect(gate.lastVoiceAt == .distantPast)
    }

    @Test("a loud buffer while not speaking trips lastVoiceAt and counts it")
    func ingestLoudBufferTripsVoice() {
        var gate = VoiceGate()
        let outcome = gate.ingest(level: 1.0, now: Self.epoch, speaking: false, energyInterruptAllowed: false)
        #expect(outcome == .none)
        #expect(gate.lastVoiceAt == Self.epoch)
        #expect(gate.voiceTripCount == 1)
    }

    @Test("sustained energy while speaking fires an energy trip after four buffers")
    func ingestEnergyTripAfterFourBuffers() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.001
        var lastOutcome: VoiceGate.MicLevelOutcome = .none
        for _ in 0..<4 {
            lastOutcome = gate.ingest(level: 1.0, now: Self.epoch, speaking: true, energyInterruptAllowed: true)
        }
        #expect(lastOutcome == .energyTrip(level: 1.0, floor: 0.001))
        #expect(gate.loudBufferCount == 0)
    }

    @Test("energy trip never fires when energy is uninformative, even while speaking loudly")
    func ingestNoTripWhenUninformative() {
        var gate = VoiceGate()
        gate.energyInformative = false
        var outcome: VoiceGate.MicLevelOutcome = .none
        for _ in 0..<6 {
            outcome = gate.ingest(level: 1.0, now: Self.epoch, speaking: true, energyInterruptAllowed: true)
        }
        #expect(outcome == .none)
    }

    @Test("energy trip never fires when the caller says interrupts are not allowed")
    func ingestNoTripWhenNotAllowed() {
        var gate = VoiceGate()
        var outcome: VoiceGate.MicLevelOutcome = .none
        for _ in 0..<6 {
            outcome = gate.ingest(level: 1.0, now: Self.epoch, speaking: true, energyInterruptAllowed: false)
        }
        #expect(outcome == .none)
    }

    @Test("loudBufferCount decays when the level drops back below threshold")
    func ingestLoudBufferCountDecays() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.001
        _ = gate.ingest(level: 1.0, now: Self.epoch, speaking: true, energyInterruptAllowed: true)
        _ = gate.ingest(level: 1.0, now: Self.epoch, speaking: true, energyInterruptAllowed: true)
        #expect(gate.loudBufferCount == 2)
        _ = gate.ingest(level: 0.0, now: Self.epoch, speaking: true, energyInterruptAllowed: true)
        #expect(gate.loudBufferCount == 1)
    }

    // MARK: harvestSpeechSample

    @Test("harvesting pulls recent levels since the watermark into speechLevels")
    func harvestSpeechSample() {
        var gate = VoiceGate()
        gate.recentLevels = [
            (at: Self.epoch.addingTimeInterval(-2), level: 0.01),  // too old, before the 1s cutoff
            (at: Self.epoch.addingTimeInterval(-0.5), level: 0.02),
            (at: Self.epoch, level: 0.03),
        ]
        gate.harvestSpeechSample(now: Self.epoch)
        #expect(gate.speechLevels == [0.02, 0.03])
        #expect(gate.speechSampleWatermark == Self.epoch)
        #expect(gate.speechSampleUntil == Self.epoch.addingTimeInterval(0.5))
    }

    @Test("speechLevels is capped at 400 samples")
    func harvestSpeechSampleCaps() {
        var gate = VoiceGate()
        gate.speechLevels = Array(repeating: Float(0.01), count: 400)
        gate.recentLevels = [(at: Self.epoch, level: 0.02)]
        gate.harvestSpeechSample(now: Self.epoch)
        #expect(gate.speechLevels.count == 400)
        #expect(gate.speechLevels.last == 0.02)
    }

    // MARK: resetCalibration

    @Test("resetCalibration clears speech samples and threshold but leaves noiseFloor/lastVoiceAt alone")
    func resetCalibration() {
        var gate = VoiceGate()
        gate.noiseFloor = 0.5
        gate.lastVoiceAt = Self.epoch
        gate.speechLevels = [0.1, 0.2]
        gate.calibratedThreshold = 0.3
        gate.energyInformative = false
        gate.lastLoggedThreshold = 0.3
        gate.resetCalibration()
        #expect(gate.speechLevels.isEmpty)
        #expect(gate.calibratedThreshold == nil)
        #expect(gate.energyInformative)
        #expect(gate.lastLoggedThreshold == -1)
        #expect(gate.noiseFloor == 0.5)
        #expect(gate.lastVoiceAt == Self.epoch)
    }

    // MARK: heartbeatStats

    @Test("heartbeatStats captures trips then resets the counter")
    func heartbeatStats() {
        var gate = VoiceGate()
        gate.voiceTripCount = 7
        gate.recentLevels = [(at: Self.epoch, level: 0.1), (at: Self.epoch, level: 0.2)]
        let stats = gate.heartbeatStats()
        #expect(stats.trips == 7)
        #expect(gate.voiceTripCount == 0)
        #expect(stats.speechSampleCount == gate.speechLevels.count)
    }

    // MARK: endpointDecision — the four text-idle x voice-quiet/overruled combinations

    @Test("holds when text is not yet idle past the required pause")
    func endpointHoldsBeforeTextIdle() {
        let gate = VoiceGate()
        let decision = gate.endpointDecision(now: Self.epoch, textIdle: 0.5, requiredPauseSeconds: 1.4)
        #expect(decision == .hold(voiceIdle: .infinity))
    }

    @Test("fires textonly when energy is uninformative and text is idle")
    func endpointFiresTextOnlyWhenUninformative() {
        var gate = VoiceGate()
        gate.energyInformative = false
        let decision = gate.endpointDecision(now: Self.epoch, textIdle: 2.0, requiredPauseSeconds: 1.4)
        #expect(decision == .fire(via: "textonly", voiceIdle: .infinity))
    }

    @Test("holds when text is idle but voice is still recent (energy informative, not overruled)")
    func endpointHoldsOnRecentVoice() {
        var gate = VoiceGate()
        gate.lastVoiceAt = Self.epoch  // voiceIdle = 0 at `now`
        let decision = gate.endpointDecision(now: Self.epoch, textIdle: 2.0, requiredPauseSeconds: 1.4)
        #expect(decision == .hold(voiceIdle: 0))
    }

    @Test("fires both when text is idle and voice has also gone quiet past the pause")
    func endpointFiresBothWhenVoiceQuietToo() {
        var gate = VoiceGate()
        gate.lastVoiceAt = Self.epoch.addingTimeInterval(-2.0)
        let decision = gate.endpointDecision(now: Self.epoch, textIdle: 2.0, requiredPauseSeconds: 1.4)
        #expect(decision == .fire(via: "both", voiceIdle: 2.0))
    }

    @Test("fires overrule when voice keeps tripping (not yet quiet) but no text has changed for voiceTrustSeconds")
    func endpointFiresOverruleWhenVoiceIsStale() {
        var gate = VoiceGate()
        let now = Self.epoch.addingTimeInterval(VoiceGate.voiceTrustSeconds + 1)
        // Voice tripped recently enough that it is NOT quiet past the 1.4s
        // pause (voiceIdle = 0.1), yet text has been idle for well over
        // voiceTrustSeconds — the overrule path, distinct from "both".
        gate.lastVoiceAt = now.addingTimeInterval(-0.1)
        let decision = gate.endpointDecision(
            now: now, textIdle: VoiceGate.voiceTrustSeconds + 1, requiredPauseSeconds: 1.4)
        guard case .fire(let via, let voiceIdle) = decision else {
            Issue.record("expected .fire, got \(decision)")
            return
        }
        #expect(via == "overrule")
        #expect(abs(voiceIdle - 0.1) < 0.001)
    }

    // MARK: gatedFlushDecision — the four reasons

    @Test("tailSettled: a post-close final followed by a quiet beat")
    func gatedFlushTailSettled() {
        let gate = VoiceGate()
        let closeAt = Self.epoch
        let decision = gate.gatedFlushDecision(
            now: closeAt.addingTimeInterval(0.5),
            closeAt: closeAt,
            lastTranscriptEventAt: closeAt.addingTimeInterval(0.1),  // sinceTranscript = 0.4 > 0.35
            lastFinalAt: closeAt.addingTimeInterval(0.2),            // > closeAt
            volatileTextEmpty: true)
        guard case .tailSettled(let sinceClose) = decision else {
            Issue.record("expected .tailSettled, got \(String(describing: decision))")
            return
        }
        #expect(abs(sinceClose - 0.5) < 0.001)
    }

    @Test("preSettled: the last final predates the close and nothing is buffered")
    func gatedFlushPreSettled() {
        let gate = VoiceGate()
        let closeAt = Self.epoch
        let decision = gate.gatedFlushDecision(
            now: closeAt.addingTimeInterval(0.7),
            closeAt: closeAt,
            lastTranscriptEventAt: closeAt.addingTimeInterval(-5),
            lastFinalAt: closeAt.addingTimeInterval(-1),
            volatileTextEmpty: true)
        #expect(decision == .preSettled)
    }

    @Test("tailQuiet: the recognizer went quiet without finalizing")
    func gatedFlushTailQuiet() {
        let gate = VoiceGate()
        let closeAt = Self.epoch
        let decision = gate.gatedFlushDecision(
            now: closeAt.addingTimeInterval(1.0),
            closeAt: closeAt,
            lastTranscriptEventAt: closeAt.addingTimeInterval(-4),  // sinceTranscript = 5 > 1.5
            lastFinalAt: closeAt.addingTimeInterval(-10),
            volatileTextEmpty: false)
        guard case .tailQuiet(let sinceClose) = decision else {
            Issue.record("expected .tailQuiet, got \(String(describing: decision))")
            return
        }
        #expect(abs(sinceClose - 1.0) < 0.001)
    }

    @Test("ceiling: nothing else settled, but the hard ceiling passed")
    func gatedFlushCeiling() {
        let gate = VoiceGate()
        let closeAt = Self.epoch
        let decision = gate.gatedFlushDecision(
            now: closeAt.addingTimeInterval(5.0),
            closeAt: closeAt,
            lastTranscriptEventAt: closeAt.addingTimeInterval(4.9),  // recent transcript activity, sinceTranscript small
            lastFinalAt: closeAt.addingTimeInterval(-10),
            volatileTextEmpty: false)
        guard case .ceiling(let sinceClose) = decision else {
            Issue.record("expected .ceiling, got \(String(describing: decision))")
            return
        }
        #expect(abs(sinceClose - 5.0) < 0.001)
    }

    @Test("nothing settled yet returns nil")
    func gatedFlushNil() {
        let gate = VoiceGate()
        let closeAt = Self.epoch
        let decision = gate.gatedFlushDecision(
            now: closeAt.addingTimeInterval(0.2),
            closeAt: closeAt,
            lastTranscriptEventAt: closeAt.addingTimeInterval(0.1),
            lastFinalAt: closeAt.addingTimeInterval(-10),
            volatileTextEmpty: false)
        #expect(decision == nil)
    }

    // MARK: requiredPauseSeconds (disabled smart-pause table)

    @Test("requiredPauseSeconds always returns the flat configured pause while smart pause is disabled")
    func requiredPauseSecondsDisabled() {
        #expect(VoiceGate.smartPauseEnabled == false)
        #expect(VoiceGate.requiredPauseSeconds(finals: ["and"], pauseSeconds: 1.4) == 1.4)
        #expect(VoiceGate.requiredPauseSeconds(finals: ["A complete sentence."], pauseSeconds: 1.4) == 1.4)
        #expect(VoiceGate.requiredPauseSeconds(finals: [], pauseSeconds: 1.4) == 1.4)
    }
}
