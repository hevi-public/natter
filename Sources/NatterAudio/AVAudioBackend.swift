import AVFoundation
import Foundation
import NatterSupport
import Synchronization

/// A one-shot flag set from the player node's completion callback (which
/// arrives on an AVFoundation-owned thread) and read from the playback task.
/// Same reason for being a class as `RenderCounter` below: the callback closure
/// cannot capture a noncopyable `Atomic`, and capturing the backend would make
/// the node hold the object that holds the engine.
private final class RenderFlag: Sendable {
    private let value = Atomic<Bool>(false)
    func set() { value.store(true, ordering: .relaxed) }
    var isSet: Bool { value.load(ordering: .relaxed) }
}

/// A render-thread heartbeat: incremented from a tap closure, read from
/// anywhere. A class rather than an `Atomic` stored on the backend because a
/// tap closure cannot capture a noncopyable value, and capturing the backend
/// itself would make the engine's own tap hold the object that holds the
/// engine.
private final class RenderCounter: Sendable {
    private let value = Atomic<UInt64>(0)
    func increment() { value.wrappingAdd(1, ordering: .relaxed) }
    var count: UInt64 { value.load(ordering: .relaxed) }
}

/// The live `AudioBackend`: the `AVAudioEngine` half of `ChatEngine`, moved
/// VERBATIM from ChatEngine.swift at commit 6936d0b in PR 0.6 — graph setup
/// 1139–1170, configuration-change observer 1180–1190, prepare/start
/// 1192–1193, the playback wait loop 1270–1279, `installMicTap` 1337–1416,
/// the teardown lines 1460–1463 and 1467–1471, `convertWavToBuffer`
/// 2802–2829 — comments included. Lived in SpeechChatCore until PR 1.4 moved
/// it here, verbatim except for the `restartAfterConfigChange()` split
/// (see below) and extracting `meanAbsLevel` out of the tap closure.
///
/// Every graph mutation is still called from the engine actor (L3); the only
/// code on the audio render thread is the tap closure, which captures the
/// gate, two continuations-as-closures and its converter (E.2).
///
/// `@unchecked Sendable`: the protocol is `Sendable` so the playback pump can
/// hold the backend from a detached task, and `AVAudioEngine` /
/// `AVAudioPlayerNode` are not `Sendable`. This is the ONE budgeted unsafe
/// site for Audio in the plan (§1.6: "one in Audio (tap)"); the tap's
/// `AVAudioConverter` capture rides inside it rather than taking a second.
public final class AVAudioBackend: AudioBackend, @unchecked Sendable {
    public let playbackFormat: AVAudioFormat
    private var audio: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configChangeObserver: (any NSObjectProtocol)?

    // The gate/format/callbacks from the most recent `installMicTap` call,
    // kept so `restartAfterConfigChange()` can reinstall the tap without the
    // engine re-supplying them (they never change across a device swap: the
    // gate and the recognizer's analyzer format are the session's, not the
    // device's).
    private var lastGate: (any MicGateReading)?
    private var lastAnalyzerFormat: AVAudioFormat?
    private var lastOnLevel: (@Sendable (Float) -> Void)?
    private var lastOnBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    // Also kept for `rebuildAfterConfigChange()`, which builds a whole new
    // engine: the AEC request from `configure` (voice processing has to be
    // re-enabled on the new input node before any format is read) and the
    // `onChange` closure from `observeConfigurationChanges` (the registration
    // is scoped by `object:`, so the new engine needs its own).
    private var lastEchoCancellation = false
    private var lastOnChange: (@Sendable () -> Void)?

    private let inputRenders = RenderCounter()
    private let outputRenders = RenderCounter()

    public init() throws {
        // Fixed playback format for the whole session. Reconnecting the player
        // per-file while the engine runs with voice processing enabled can
        // kill the mic input path, so wavs are converted to this format
        // instead of the graph being rewired to match them.
        guard let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else {
            throw CLIError("cannot create playback format")
        }
        self.playbackFormat = playbackFormat
    }

    public func configure(echoCancellation: Bool) throws -> AudioGraphReport {
        lastEchoCancellation = echoCancellation
        return buildGraph(echoCancellation: echoCancellation)
    }

    /// Creates the engine, attaches the player, connects it to the main mixer
    /// at the fixed `playbackFormat` and enables voice processing when asked.
    /// Shared by `configure` and `rebuildAfterConfigChange` so a rebuilt graph
    /// is built in exactly the order the first one was. Installs no taps, and
    /// neither prepares nor starts.
    private func buildGraph(echoCancellation: Bool) -> AudioGraphReport {
        let audio = AVAudioEngine()
        let input = audio.inputNode
        let player = AVAudioPlayerNode()
        audio.attach(player)
        audio.connect(player, to: audio.mainMixerNode, format: playbackFormat)
        self.audio = audio
        self.player = player

        var aec = echoCancellation
        var aecFailure: String?
        if aec {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                // Falling back silently made traces unreadable: with AEC off
                // the engine IGNORES the mic while speaking, so both "it
                // stopped hearing me" and "it barges in on its own voice"
                // hinge on this flag, and neither was recorded anywhere.
                aec = false
                aecFailure = error.localizedDescription
            }
        }
        return AudioGraphReport(aecActive: aec, aecFailure: aecFailure)
    }

    /// Cheap mic level estimate (sampled, not full RMS) for fast barge-in:
    /// recognition takes over a second, energy shows up in ~100ms. Extracted
    /// out of the tap closure in PR 1.4 so it has a name and a unit test;
    /// behaviour (stride, `abs`, mean over the samples visited) unchanged.
    public static func meanAbsLevel(_ samples: UnsafePointer<Float>, count: Int, stride: Int) -> Float {
        var levelAccumulator: Float = 0
        var sampleCount = 0
        for i in Swift.stride(from: 0, to: count, by: stride) {
            levelAccumulator += abs(samples[i])
            sampleCount += 1
        }
        return levelAccumulator / Float(max(sampleCount, 1))
    }

    /// Installs (or reinstalls) the mic tap for the input node's CURRENT
    /// format. Called at startup and again after an audio configuration
    /// change, when the format may differ.
    public func installMicTap(
        gate: any MicGateReading,
        analyzerFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        guard let audio else {
            throw CLIError("installMicTap called before the audio graph was configured")
        }
        lastGate = gate
        lastAnalyzerFormat = analyzerFormat
        lastOnLevel = onLevel
        lastOnBuffer = onBuffer
        installMixerTap(on: audio)
        let input = audio.inputNode
        input.removeTap(onBus: 0)
        // With voice processing enabled the input node delivers a multichannel
        // format (processed mic + echo-reference channels). Channel 0 is the
        // processed mic signal — extract it to mono before resampling, otherwise
        // the downmix across reference channels turns speech into near-silence.
        let micFormat = input.outputFormat(forBus: 0)
        guard micFormat.commonFormat == .pcmFormatFloat32,
              micFormat.sampleRate > 0,
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: micFormat.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let converter = AVAudioConverter(from: monoFormat, to: analyzerFormat)
        else {
            throw CLIError("cannot convert \(micFormat) to \(analyzerFormat)")
        }
        let inputRenders = self.inputRenders
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
            // Ahead of the gate check on purpose: the tap fires on hardware
            // buffers whether or not the gate is open, so this still ticks in
            // push-to-talk mode.
            inputRenders.increment()
            // Push-to-talk gate: while closed, the analyzer is fed SILENCE
            // instead of nothing. Cutting the feed entirely starved the
            // recognizer of the audio it needs to finalize what it already
            // heard — the audited root cause of gated modes losing trailing
            // sentences. Silence keeps its clock running so pending speech
            // flushes as finals; mic CONTENT still never leaves the gate,
            // and level metering / calibration pause while closed.
            let open = gate.isOpen()
            guard let src = buffer.floatChannelData, buffer.frameLength > 0,
                  let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength)
            else { return }
            mono.frameLength = buffer.frameLength
            if open {
                memcpy(mono.floatChannelData![0], src[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
            } else {
                memset(mono.floatChannelData![0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }

            // Cheap mic level estimate (sampled, not full RMS) for fast barge-in:
            // recognition takes over a second, energy shows up in ~100ms.
            // Skipped while gated so zeros don't corrupt floor/calibration.
            if open {
                onLevel(Self.meanAbsLevel(mono.floatChannelData![0], count: Int(mono.frameLength), stride: 16))
            }

            let ratio = analyzerFormat.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }
            // `AVAudioConverter.convert(to:error:withInputFrom:)` calls this
            // block synchronously and repeatedly on the calling thread (the
            // audio render thread, here) — never concurrently — but its type
            // is `@Sendable`, so Swift 6 flags the capture of `mono` (not
            // `Sendable`) and the mutation of `fed` as if another thread
            // could reach them. `nonisolated(unsafe)` on both is safe under
            // that single-threaded-callback contract; this rides inside the
            // one budgeted unsafe site for Audio (§1.6's "one in Audio
            // (tap)"), matching the plan's note that the converter capture
            // "rides inside it rather than taking a second."
            nonisolated(unsafe) var fed = false
            nonisolated(unsafe) let monoRef = mono
            var convError: NSError?
            converter.convert(to: converted, error: &convError) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return monoRef
            }
            if convError == nil, converted.frameLength > 0 {
                onBuffer(converted)
            }
        }
    }

    /// The OUTPUT half's heartbeat. The mixer renders every cycle the output
    /// pulls it, silence included, and a tap is not a connection — so this
    /// reads the output path without rewiring the player → mixer connection
    /// that `init`'s comment protects. `format: nil` takes the bus's own
    /// format, so a device swap cannot make this tap a format mismatch.
    private func installMixerTap(on audio: AVAudioEngine) {
        let mixer = audio.mainMixerNode
        mixer.removeTap(onBus: 0)
        let outputRenders = self.outputRenders
        mixer.installTap(onBus: 0, bufferSize: 4096, format: nil) { _, _ in
            outputRenders.increment()
        }
    }

    public func observeConfigurationChanges(_ onChange: @escaping @Sendable () -> Void) {
        lastOnChange = onChange
        guard let audio else { return }
        // A default-device change (earphones in/out, AirPods connecting)
        // stops the engine and can change the input format — without handling
        // this, the mic dies silently mid-conversation and transcription
        // simply halts (observed in the field via the debug log).
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audio,
            queue: nil
        ) { _ in
            onChange()
        }
    }

    public func start() throws {
        guard let audio else {
            throw CLIError("audio start called before the audio graph was configured")
        }
        audio.prepare()
        try audio.start()
    }

    public var inputSampleRate: Double {
        audio?.inputNode.outputFormat(forBus: 0).sampleRate ?? 0
    }

    public var inputRenderCount: UInt64 { inputRenders.count }
    public var outputRenderCount: UInt64 { outputRenders.count }

    /// The engine stopped itself because the audio device configuration
    /// changed (`AVAudioEngineConfigurationChange`, observed via
    /// `observeConfigurationChanges`). Reinstalls the tap for the (possibly
    /// new) input format, using the gate/analyzer-format/callbacks from the
    /// most recent `installMicTap` call, and restarts the graph — the
    /// analyzer keeps consuming the same input stream. Split out of
    /// `ChatEngine.handleAudioConfigChange` in PR 1.4: this is the audio
    /// half (reinstall, start, report the new rate); the calibration reset
    /// and the `.session(.recovered)` cue are not audio facts and stay with
    /// the caller, which since natter#49 defers them to the policy's
    /// `.recovered` verdict. Returns the input sample rate.
    public func restartAfterConfigChange() throws -> Double {
        guard let audio, let lastGate, let lastAnalyzerFormat, let lastOnLevel, let lastOnBuffer else {
            throw CLIError("restartAfterConfigChange called before installMicTap")
        }
        // `prepare()` BEFORE the format read inside `installMicTap`: Apple
        // uninitializes the engine when it posts
        // `AVAudioEngineConfigurationChange`, and an uninitialized engine still
        // reports the PREVIOUS device's input format — a tap installed against
        // it never fires (natter#49).
        audio.prepare()
        try installMicTap(
            gate: lastGate,
            analyzerFormat: lastAnalyzerFormat,
            onLevel: lastOnLevel,
            onBuffer: lastOnBuffer
        )
        try start()
        return inputSampleRate
    }

    /// The ladder's second rung: the graph is thrown away and rebuilt against
    /// whatever device is there now, because a restart that returns without
    /// throwing is not evidence the graph passes audio (natter#49). Voice
    /// processing is never toggled on the EXISTING engine — that is itself a
    /// configuration change — so it is re-enabled here, on the new input node,
    /// before any format is read.
    public func rebuildAfterConfigChange() throws -> AudioGraphReport {
        guard let lastGate, let lastAnalyzerFormat, let lastOnLevel, let lastOnBuffer else {
            throw CLIError("rebuildAfterConfigChange called before installMicTap")
        }
        // The observer goes first: the dying engine posts its own
        // configuration changes as it is torn down, and a re-entrant recovery
        // attempt mid-rebuild is how one route change becomes a storm.
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        if let audio {
            audio.inputNode.removeTap(onBus: 0)
            audio.mainMixerNode.removeTap(onBus: 0)
            player?.stop()
            audio.stop()
        }
        audio = nil
        player = nil

        let report = buildGraph(echoCancellation: lastEchoCancellation)
        guard let audio else {
            throw CLIError("rebuildAfterConfigChange could not build a new audio graph")
        }
        audio.prepare()
        try installMicTap(
            gate: lastGate,
            analyzerFormat: lastAnalyzerFormat,
            onLevel: lastOnLevel,
            onBuffer: lastOnBuffer
        )
        // On the NEW engine object: `observeConfigurationChanges` registers
        // with `object: audio`, so the old registration would never fire again.
        if let lastOnChange {
            observeConfigurationChanges(lastOnChange)
        }
        try start()
        return report
    }

    /// How many extra 100 ms steps a `.dataPlayedBack` callback is given to
    /// land after the buffer's computed duration has elapsed, before the
    /// sentence is called `.dropped`. The output has its own buffering, so the
    /// callback legitimately trails the arithmetic; a false `.dropped` costs an
    /// audible replay of a sentence the user already heard, which is worse than
    /// 300 ms of quiet at the end of a rare one. Only ever paid on the path
    /// that would otherwise report a drop.
    private static let playedBackGraceSteps = 3

    public func play(
        _ buffer: AVAudioPCMBuffer, whileCurrent isCurrent: @escaping @Sendable () -> Bool
    ) async -> PlaybackOutcome {
        // No graph at all: nothing was scheduled, so nothing rendered. Before
        // natter#49 this returned `Void` and the sentence counted as spoken.
        guard let player else { return isCurrent() ? .dropped : .interrupted }
        let playedBack = RenderFlag()
        schedule(buffer, on: player) { playedBack.set() }
        // Wait out the buffer's duration rather than trusting completion
        // callbacks (which are unreliable across stop()), checking for
        // interruption as we go. Unchanged, deliberately: the callback below
        // is read AFTER this loop, never as an early exit, so the moment a
        // sentence ends is exactly the moment it was before natter#49.
        var remaining = Double(buffer.frameLength) / playbackFormat.sampleRate
        var interrupted = false
        while remaining > 0 {
            // `if` rather than a second `while` condition so the loop's exit
            // reason is legible without asking `isCurrent()` once more: the
            // count of epoch checks per sentence is itself pinned
            // (`NullAudioBackendPlaybackTests.honoursEpochBump`).
            if !isCurrent() { interrupted = true; break }
            try? await Task.sleep(for: .milliseconds(100))
            remaining -= 0.1
        }
        guard !interrupted else { return .interrupted }
        // Corroboration, not an early exit: a stopped engine has already
        // purged whatever was scheduled, so no callback is ever coming and
        // waiting the full grace out would only delay the replay. While it
        // IS running the callback is still allowed to trail.
        var grace = Self.playedBackGraceSteps
        while grace > 0, !playedBack.isSet, isCurrent(), audio?.isRunning == true {
            try? await Task.sleep(for: .milliseconds(100))
            grace -= 1
        }
        guard isCurrent() else { return .interrupted }
        // INV-AUDIORECOVERY-single-writer: the engine's own health reports are
        // not evidence (ADR 0014), so `.playedThrough` rests on the render-side
        // callback alone — `isRunning` above can only shorten the wait for it,
        // never stand in for it.
        return playedBack.isSet ? .playedThrough : .dropped
    }

    /// Schedules and starts playback. `AVAudioPlayerNode.scheduleBuffer(_:completionHandler:)`
    /// has an `async` sibling (`scheduleBuffer(_:) async`), and calling the
    /// completion-handler form directly from `play` (an `async` function)
    /// produced "consider using asynchronous alternative function" — the
    /// pre-existing warning this PR was asked to fix properly. The intent
    /// (fire-and-forget scheduling, not awaiting completion — `play` tracks
    /// the buffer's duration itself below, not the node's completion
    /// callback) is exactly what the non-`async` completion-handler form is
    /// for, so the fix is to make the call from a synchronous, non-`async`
    /// context instead of switching to the `async` sibling (which would
    /// await scheduling completion that nothing here needs) or reaching for
    /// `@preconcurrency`. No behaviour change: same two calls, same order,
    /// still synchronous, still on whatever thread `play` runs on.
    ///
    /// natter#49 added `onPlayedBack` without disturbing any of that. The
    /// scheduling is still fire-and-forget — nothing awaits the callback, and
    /// `play`'s wait loop is still the duration it always was; the handler only
    /// flips a flag `play` reads once the wait is over, so that "the duration
    /// elapsed" and "a frame was actually rendered" stop being the same claim.
    /// `.dataPlayedBack` rather than `.dataRendered` on purpose: rendered means
    /// the node handed the data on, played back means the output consumed it,
    /// and a purged buffer produces neither.
    private func schedule(
        _ buffer: AVAudioPCMBuffer,
        on player: AVAudioPlayerNode,
        onPlayedBack: @escaping @Sendable () -> Void
    ) {
        player.scheduleBuffer(
            buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack
        ) { _ in
            onPlayedBack()
        }
        player.play()
    }

    public func stopPlayback() {
        player?.stop()
    }

    public func stop() {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        if let audio {
            audio.inputNode.removeTap(onBus: 0)
            audio.mainMixerNode.removeTap(onBus: 0)
            audio.stop()
        }
    }
}

/// Reads a wav file fully and converts it to `format` so it can be scheduled
/// on a player whose connection format never changes after engine start.
public func convertWavToBuffer(at url: URL, format: AVAudioFormat) -> AVAudioPCMBuffer? {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0,
          let source = AVAudioPCMBuffer(
              pcmFormat: file.processingFormat,
              frameCapacity: AVAudioFrameCount(file.length)
          ),
          (try? file.read(into: source)) != nil
    else { return nil }
    if file.processingFormat == format { return source }
    guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return nil }
    let ratio = format.sampleRate / file.processingFormat.sampleRate
    let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 16
    guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    // Same `AVAudioConverter.convert(to:error:withInputFrom:)` contract as
    // `installMicTap`'s converter above (synchronous, repeated, single-thread
    // callback; the block's `@Sendable` type is stricter than the actual
    // guarantee): a second, structurally identical occurrence of the pattern
    // plan §1.6 budgeted once for "the tap" specifically. Flagging here
    // rather than silently folding it into that budget line — this call
    // runs on a detached wav-generation task, not the audio render thread,
    // so it is a second site the plan should account for, not a stretch of
    // the first.
    nonisolated(unsafe) var fed = false
    nonisolated(unsafe) let sourceRef = source
    var convError: NSError?
    converter.convert(to: converted, error: &convError) { _, outStatus in
        if fed {
            outStatus.pointee = .endOfStream
            return nil
        }
        fed = true
        outStatus.pointee = .haveData
        return sourceRef
    }
    guard convError == nil, converted.frameLength > 0 else { return nil }
    return converted
}
