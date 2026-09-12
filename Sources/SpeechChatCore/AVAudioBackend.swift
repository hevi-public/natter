import AVFoundation
import Foundation
import NatterAudio

/// The live `AudioBackend`: the `AVAudioEngine` half of `ChatEngine`, moved
/// VERBATIM from ChatEngine.swift at commit 6936d0b in PR 0.6 — graph setup
/// 1139–1170, configuration-change observer 1180–1190, prepare/start
/// 1192–1193, the playback wait loop 1270–1279, `installMicTap` 1337–1416,
/// the teardown lines 1460–1463 and 1467–1471, `convertWavToBuffer`
/// 2802–2829 — comments included. Lives here until PR 1.4 moves it into
/// NatterAudio as `AudioGraph` + `PlaybackPort`.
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
final class AVAudioBackend: AudioBackend, @unchecked Sendable {
    let playbackFormat: AVAudioFormat
    private var audio: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configChangeObserver: (any NSObjectProtocol)?

    init() throws {
        // Fixed playback format for the whole session. Reconnecting the player
        // per-file while the engine runs with voice processing enabled can
        // kill the mic input path, so wavs are converted to this format
        // instead of the graph being rewired to match them.
        guard let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else {
            throw CLIError("cannot create playback format")
        }
        self.playbackFormat = playbackFormat
    }

    func configure(echoCancellation: Bool) throws -> AudioGraphReport {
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

    /// Installs (or reinstalls) the mic tap for the input node's CURRENT
    /// format. Called at startup and again after an audio configuration
    /// change, when the format may differ.
    func installMicTap(
        gate: any MicGateReading,
        analyzerFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        guard let audio else {
            throw CLIError("installMicTap called before the audio graph was configured")
        }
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
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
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
                var levelAccumulator: Float = 0
                let frames = Int(mono.frameLength)
                let samples = mono.floatChannelData![0]
                var sampleCount = 0
                for i in stride(from: 0, to: frames, by: 16) {
                    levelAccumulator += abs(samples[i])
                    sampleCount += 1
                }
                onLevel(levelAccumulator / Float(max(sampleCount, 1)))
            }

            let ratio = analyzerFormat.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }
            var fed = false
            var convError: NSError?
            converter.convert(to: converted, error: &convError) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return mono
            }
            if convError == nil, converted.frameLength > 0 {
                onBuffer(converted)
            }
        }
    }

    func observeConfigurationChanges(_ onChange: @escaping @Sendable () -> Void) {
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

    func start() throws {
        guard let audio else {
            throw CLIError("audio start called before the audio graph was configured")
        }
        audio.prepare()
        try audio.start()
    }

    var inputSampleRate: Double {
        audio?.inputNode.outputFormat(forBus: 0).sampleRate ?? 0
    }

    func play(_ buffer: AVAudioPCMBuffer, whileCurrent isCurrent: @escaping @Sendable () -> Bool) async {
        guard let player else { return }
        player.scheduleBuffer(buffer, completionHandler: nil)
        player.play()
        // Wait out the buffer's duration rather than trusting completion
        // callbacks (which are unreliable across stop()), checking for
        // interruption as we go.
        var remaining = Double(buffer.frameLength) / playbackFormat.sampleRate
        while remaining > 0, isCurrent() {
            try? await Task.sleep(for: .milliseconds(100))
            remaining -= 0.1
        }
    }

    func stopPlayback() {
        player?.stop()
    }

    func stop() {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        if let audio {
            audio.inputNode.removeTap(onBus: 0)
            audio.stop()
        }
    }
}

/// Reads a wav file fully and converts it to `format` so it can be scheduled
/// on a player whose connection format never changes after engine start.
func convertWavToBuffer(at url: URL, format: AVAudioFormat) -> AVAudioPCMBuffer? {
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
    var fed = false
    var convError: NSError?
    converter.convert(to: converted, error: &convError) { _, outStatus in
        if fed {
            outStatus.pointee = .endOfStream
            return nil
        }
        fed = true
        outStatus.pointee = .haveData
        return source
    }
    guard convError == nil, converted.frameLength > 0 else { return nil }
    return converted
}
