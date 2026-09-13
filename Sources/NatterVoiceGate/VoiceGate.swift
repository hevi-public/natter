import Foundation

/// Client side. Pure numeric calibration and endpointing, moved verbatim out
/// of `ChatEngine` (plan §3 PR 3.3): the noise-floor EMA, speech-sample
/// harvesting, `recalibrateVoiceThreshold`, energy barge-in detection, and
/// the two-signal `EndpointArbiter` (`endpointDecision`/`gatedFlushDecision`)
/// including `requiredPauseSeconds` and its disabled smart-pause table,
/// moved as-is. No behaviour change: every formula, threshold and log-line
/// fragment below is byte-identical to the engine's old private state and
/// functions.
///
/// State: `noiseFloor`, `loudBufferCount`, `lastVoiceAt`, `recentLevels`,
/// `speechLevels`, `speechSampleWatermark`, `speechSampleUntil`,
/// `calibratedThreshold`, `energyInformative`, `voiceTripCount`,
/// `lastLoggedThreshold`.
///
/// `echoCooldownUntil` was offered as a candidate for this move but stays in
/// `ChatEngine`: it gates whether a *transcript event* is considered at all
/// after AEC-less playback (paired with `announcementEcho`, which didn't
/// move either — see NatterUtterance's PR 3.2 note), and nothing about its
/// own read/write logic touches mic levels, noise floor or threshold math.
///
/// `ChatEngine` keeps every `log(...)` call (this is a value type with no
/// recorder access) and the ordering of when each method is called;
/// mutating methods return the outcome — a decision enum, or the exact log
/// line text — for the engine to act on or forward to `log(...)`.
public struct VoiceGate: Sendable {
    /// Noise floor tracked while the bot is silent; used by fast energy barge-in.
    public var noiseFloor: Float = 0.005
    public var loudBufferCount = 0
    /// Last time mic energy exceeded the voice threshold (while not speaking);
    /// the audio-level end-of-speech signal.
    public var lastVoiceAt: Date = .distantPast
    /// Recent mic levels (~12s, timestamped) for the heartbeat's percentile
    /// stats and for backfilling speech samples when volatile text grows.
    public var recentLevels: [(at: Date, level: Float)] = []
    /// Mic levels from just before recognizer-confirmed speech events — i.e.
    /// while the user was demonstrably talking. Median = speech level.
    public var speechLevels: [Float] = []
    /// High-water mark of audio already harvested into `speechLevels`.
    public var speechSampleWatermark: Date = .distantPast
    /// Volatile growth stamps this a little into the future; the noise-floor
    /// EMA must not absorb buffers while the user is audibly talking.
    public var speechSampleUntil: Date = .distantPast
    /// Geometric mean of noise floor and observed speech median; nil until
    /// enough speech has been sampled (legacy absolute threshold applies).
    public var calibratedThreshold: Float?
    /// False when calibration finds speech indistinguishable from the floor
    /// on this input — the energy signal then carries no endpoint weight.
    public var energyInformative = true
    /// Threshold crossings since the last heartbeat (rate diagnostic).
    public var voiceTripCount = 0
    public var lastLoggedThreshold: Float = -1

    public init() {}

    // MARK: - `.micLevel` handler

    public enum MicLevelOutcome: Sendable, Equatable {
        case none
        /// Sustained energy well above the noise floor while the bot talks:
        /// the caller decides barge-in vs continuation (that needs
        /// `isContinuation()`, which reads utterance/turn state this type
        /// does not own).
        case energyTrip(level: Float, floor: Float)
    }

    /// `speaking` selects which half of the original `.micLevel` case runs;
    /// `energyInterruptAllowed` folds in `bargeInMode.allowsEnergyInterrupt`
    /// and `aecActive` — both engine/config facts this type has no business
    /// knowing about.
    public mutating func ingest(level: Float, now: Date, speaking: Bool, energyInterruptAllowed: Bool) -> MicLevelOutcome {
        if !speaking {
            recentLevels.append((now, level))
            if recentLevels.count > 150 { recentLevels.removeFirst(recentLevels.count - 150) }
            let inSpeech = now < speechSampleUntil
            let threshold = currentVoiceThreshold()
            // Slow-moving average of ambient level while the bot is quiet —
            // only from quiet buffers, and never while the recognizer says
            // the user is talking: on a quiet mic speech runs below any
            // absolute constant and would get absorbed into the floor,
            // dragging the calibrated threshold up after it.
            if !inSpeech, level < max(noiseFloor * 2, threshold * 0.5) {
                noiseFloor = noiseFloor * 0.95 + level * 0.05
            }
            // Voice-activity timestamp: the audio-level silence signal for
            // endpointing (arbitrated against the text-settled signal in
            // the tick case — neither signal alone is trustworthy).
            if level > threshold {
                lastVoiceAt = now
                voiceTripCount += 1
            }
            loudBufferCount = 0
            return .none
        } else if energyInterruptAllowed, energyInformative {
            // Fast barge-in: sustained energy well above the noise floor
            // while the bot talks means the user is speaking — stop now
            // instead of waiting ~1.5s for the recognizer to produce text.
            // Gated on calibration: on a quiet mic the bot's own playback
            // residue (~0.008) measures far ABOVE the user's speech
            // (~0.001), and the residue was cancelling every reply in a
            // continuation loop (field trace, "same line came through
            // four times"). Uninformative energy = no energy barge-in
            // (text barge-in still works); a calibrated threshold raises
            // the bar proportionally.
            let bargeThreshold = max(noiseFloor * 6, 0.006, (calibratedThreshold ?? 0) * 4)
            if level > bargeThreshold {
                loudBufferCount += 1
                if loudBufferCount >= 4 {  // ~350ms of sustained sound
                    loudBufferCount = 0
                    return .energyTrip(level: level, floor: noiseFloor)
                }
            } else if loudBufferCount > 0 {
                loudBufferCount -= 1
            }
            return .none
        }
        return .none
    }

    // MARK: - speech-sample harvesting

    /// Growing volatile text = the recognizer heard words in the last second
    /// or so (it lags the audio). Harvest that stretch of mic levels as
    /// speech samples for threshold calibration — backfilled from the ring,
    /// because the recognizer delivers volatiles in bursts with
    /// multi-second freezes mid-speech (field trace), so a forward-looking
    /// window starves. Called by `ChatEngine` exactly when
    /// `UtteranceAssembler.accumulate` just bumped `lastActivity` off a
    /// non-final change (mirrors the original single `if`).
    public mutating func harvestSpeechSample(now: Date) {
        speechSampleUntil = now.addingTimeInterval(0.5)
        let cutoff = max(speechSampleWatermark, now.addingTimeInterval(-1.0))
        for entry in recentLevels where entry.at > cutoff {
            speechLevels.append(entry.level)
        }
        speechSampleWatermark = now
        if speechLevels.count > 400 { speechLevels.removeFirst(speechLevels.count - 400) }
    }

    // MARK: - threshold

    public func currentVoiceThreshold() -> Float {
        calibratedThreshold ?? max(noiseFloor * 3, 0.004)
    }

    /// "cal" = calibrated from observed speech, "leg" = legacy absolute
    /// formula (not enough speech sampled yet), "off" = energy declared
    /// uninformative (speech indistinguishable from the floor on this input).
    public func thresholdMode() -> String {
        energyInformative ? (calibratedThreshold != nil ? "cal" : "leg") : "off"
    }

    /// Re-derives the voice threshold from observed speech levels: the
    /// geometric mean of the noise floor and the speech median sits
    /// proportionally between them however quiet the mic is. (The fixed
    /// 0.004 minimum sat ABOVE this user's speech, so energy never tripped
    /// while they talked.) When speech is indistinguishable from the floor,
    /// the energy signal is declared uninformative and endpointing runs on
    /// text idle alone until the picture changes. Returns the "CALIBRATE"
    /// line to log, or nil when nothing changed enough to say so.
    public mutating func recalibrateVoiceThreshold() -> String? {
        guard speechLevels.count >= 60 else { return nil }
        let median = speechLevels.sorted()[speechLevels.count / 2]
        let informative = median > noiseFloor * 2
        let flipped = informative != energyInformative
        energyInformative = informative
        guard informative else {
            calibratedThreshold = nil
            if flipped {
                lastLoggedThreshold = -1
                return "CALIBRATE energy uninformative (speechMedian=\(Self.fmt4(median)) floor=\(Self.fmt4(noiseFloor))) — text-idle endpointing only"
            }
            return nil
        }
        let threshold = max(sqrt(noiseFloor * median), noiseFloor * 1.5)
        calibratedThreshold = threshold
        if flipped || lastLoggedThreshold <= 0 || threshold > lastLoggedThreshold * 1.25
            || threshold < lastLoggedThreshold * 0.8 {
            lastLoggedThreshold = threshold
            return "CALIBRATE thr=\(Self.fmt4(threshold)) floor=\(Self.fmt4(noiseFloor)) speechMedian=\(Self.fmt4(median)) n=\(speechLevels.count)"
        }
        return nil
    }

    public static func percentile(_ sorted: [Float], _ p: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    public static func fmt4(_ value: Float) -> String {
        String(format: "%.4f", value)
    }

    // MARK: - heartbeat

    /// The mic-level stats calibration runs on (percentiles of recent
    /// levels, threshold and its mode, trips since the last heartbeat,
    /// speech samples collected) — the "tick alive" line's calibration
    /// half; `ChatEngine` composes the rest (spk/turn/fin/vol/tIdle/vIdle)
    /// from its own and `UtteranceAssembler`'s state. Resets `voiceTripCount`
    /// after reading it, exactly as the original heartbeat did.
    public struct HeartbeatStats: Sendable {
        public let floor: Float
        public let lvl50: Float
        public let lvl95: Float
        public let threshold: Float
        public let mode: String
        public let trips: Int
        public let speechSampleCount: Int
    }

    public mutating func heartbeatStats() -> HeartbeatStats {
        let sorted = recentLevels.map(\.level).sorted()
        let stats = HeartbeatStats(
            floor: noiseFloor,
            lvl50: Self.percentile(sorted, 0.5),
            lvl95: Self.percentile(sorted, 0.95),
            threshold: currentVoiceThreshold(),
            mode: thresholdMode(),
            trips: voiceTripCount,
            speechSampleCount: speechLevels.count
        )
        voiceTripCount = 0
        return stats
    }

    // MARK: - device-change calibration reset

    /// A different input device measures differently — the collected speech
    /// samples and threshold no longer describe this mic. Deliberately does
    /// NOT touch `noiseFloor`/`loudBufferCount`/`recentLevels`/`lastVoiceAt`
    /// (the original `handleAudioConfigChange` didn't either); those recover
    /// on their own from fresh mic levels.
    public mutating func resetCalibration() {
        speechLevels.removeAll()
        calibratedThreshold = nil
        energyInformative = true
        lastLoggedThreshold = -1
    }

    // MARK: - EndpointArbiter

    /// How long energy may veto the send after the last text change. Within
    /// this window, threshold trips are treated as the user's voice (the
    /// recognizer corroborated speech recently — it just delivers volatiles
    /// in bursts with multi-second freezes). Beyond it, trips with no words
    /// to show for them are presumed non-speech room noise, and the send is
    /// released: noise costs bounded latency, never starvation (the "never
    /// sends under game audio" field symptom).
    public static let voiceTrustSeconds = 6.0

    public enum EndpointDecision: Sendable, Equatable {
        /// `voiceIdle` is handed back (rather than recomputed by the caller)
        /// so the exact "vIdle=" text in both the hold and fire log lines
        /// comes from one formula, computed once.
        case hold(voiceIdle: Double)
        case fire(via: String, voiceIdle: Double)
    }

    /// End-of-speech = BOTH silence signals agreeing, not either one. max()
    /// let whichever signal was stuck-idle fire the send: on a quiet mic the
    /// energy threshold never trips, voiceIdle grows straight through the
    /// utterance, and sends fired 60ms after a final (field trace).
    /// Requiring agreement makes a stuck-idle signal harmless — it simply
    /// defers to the other. Energy's veto has a horizon, though: while the
    /// recognizer has produced text recently, the sound energy hears is
    /// corroborated as speech and the veto holds through recognizer stalls
    /// (bursty volatile delivery freezes 3-4s mid-speech, field trace). Once
    /// NO text has changed for `voiceTrustSeconds`, whatever keeps tripping
    /// the threshold isn't producing words — presume non-speech room noise
    /// and release the send rather than hold accumulated finals hostage
    /// forever. Uninformative energy (never tripped, or flagged by
    /// calibration) never vetoes.
    public func endpointDecision(now: Date, textIdle: Double, requiredPauseSeconds: Double) -> EndpointDecision {
        let voiceIdle = lastVoiceAt == Date.distantPast
            ? Double.infinity : now.timeIntervalSince(lastVoiceAt)
        let voiceQuiet = voiceIdle > requiredPauseSeconds
        let voiceOverruled = textIdle > Self.voiceTrustSeconds
        guard textIdle > requiredPauseSeconds,
              !energyInformative || voiceQuiet || voiceOverruled else {
            return .hold(voiceIdle: voiceIdle)
        }
        let via = !energyInformative ? "textonly" : (voiceQuiet ? "both" : "overrule")
        return .fire(via: via, voiceIdle: voiceIdle)
    }

    public enum GatedFlushDecision: Sendable, Equatable {
        case tailSettled(sinceClose: Double)
        case preSettled
        case tailQuiet(sinceClose: Double)
        case ceiling(sinceClose: Double)
    }

    /// Gated close-flush: send once the recognizer has delivered the tail of
    /// the pre-close audio, or when it has clearly gone quiet, or at a hard
    /// ceiling. `closeAt`/`lastTranscriptEventAt`/`lastFinalAt` stay
    /// `ChatEngine` state (mic-gate bookkeeping, not calibration); only
    /// `lastVoiceAt` here is this type's own.
    public func gatedFlushDecision(
        now: Date, closeAt: Date, lastTranscriptEventAt: Date, lastFinalAt: Date, volatileTextEmpty: Bool
    ) -> GatedFlushDecision? {
        let sinceClose = now.timeIntervalSince(closeAt)
        let sinceTranscript = now.timeIntervalSince(lastTranscriptEventAt)
        // Tail flushed: a post-close final followed by a quiet beat.
        let tailSettled = lastFinalAt > closeAt && sinceTranscript > 0.35
        // Already settled before the close: the last final predates the
        // press, no voice was heard after it, and no volatile is pending —
        // nothing is still buffered in the recognizer.
        let preSettled = lastFinalAt <= closeAt && volatileTextEmpty
            && lastVoiceAt <= lastFinalAt && sinceClose > 0.6
        // Recognizer went quiet without finalizing (its output can simply
        // stop mid-utterance, field trace): don't hold the user's send
        // hostage — promote what we have; a straggler final later runs the
        // gated-tail repair.
        let tailQuiet = sinceClose > 0.8 && sinceTranscript > 1.5
        if tailSettled { return .tailSettled(sinceClose: sinceClose) }
        if preSettled { return .preSettled }
        if tailQuiet { return .tailQuiet(sinceClose: sinceClose) }
        if sinceClose > 4.5 { return .ceiling(sinceClose: sinceClose) }
        return nil
    }

    // MARK: - required pause

    /// The silence needed before the accumulated speech is sent, scaled by how
    /// finished the utterance sounds: a trailing connective or filler word
    /// ("and", "uh", "you know", a comma) means the speaker is collecting
    /// their thoughts, so wait much longer; no terminal punctuation waits a
    /// little longer; a completed sentence sends at the configured pause.
    /// Smart pause DISABLED at the user's request (2026-08-25): the linguistic
    /// endpointing delayed sends noticeably for their speaking style while the
    /// transcription-stall bug was being chased. Flip to true to re-enable.
    ///
    /// Moved as-is per plan §3 PR 3.3, including the table — the owner
    /// decides separately whether to delete it (plan §3, PR 3.4).
    public static let smartPauseEnabled = false

    public static func requiredPauseSeconds(finals: [String], pauseSeconds: Double) -> Double {
        guard smartPauseEnabled else { return pauseSeconds }
        let text = finals.joined(separator: " ").trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return pauseSeconds }
        if text.hasSuffix(",") { return min(pauseSeconds * 3, 2.5) }
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…"))
        // Connectives and fillers only. Common words that legitimately end
        // sentences ("that", "is", "the", …) must NOT be here — they delayed
        // every send for speakers whose sentences end plainly.
        let danglers = [
            "and", "but", "or", "so", "because", "like", "uh", "um", "eh",
            "you know", "i mean", "kind of", "sort of", "also",
            "if", "when", "could you", "can you",
        ]
        if danglers.contains(where: { stripped == $0 || stripped.hasSuffix(" " + $0) }) {
            return min(pauseSeconds * 3, 2.5)
        }
        if text.hasSuffix(".") || text.hasSuffix("!") || text.hasSuffix("?") {
            return pauseSeconds
        }
        return min(pauseSeconds * 2, 1.8)
    }
}
