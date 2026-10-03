import Foundation
import NatterTrace
import Testing

/// natter#191's always-on history file. What it must do: keep the timing
/// kinds and nothing else, tag every line with its run so sentences can be
/// joined across a file many sessions share, and survive two processes
/// appending to it at once.
struct SpeechTimingSinkTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-timing-sink-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("speech-timing.jsonl")
    }

    private func lines(_ url: URL) throws -> [[String: Any]] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    }

    private static let at = JSONLSink.millisecondGrid(Date(timeIntervalSince1970: 1_790_000_000))
    private static let start = RecordedEvent(t: 0, at: at, kind: .engineStart(
        capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1))
    private static func synth(_ sentence: Int, t: Double = 1) -> RecordedEvent {
        RecordedEvent(t: t, at: at, kind: .ttsSynth(
            sentence: sentence, type: "reply", voice: nil, characters: 20, words: 4,
            seconds: 0.5, outcome: "rendered"))
    }
    private static func play(_ sentence: Int, t: Double = 3) -> RecordedEvent {
        RecordedEvent(t: t, at: at, kind: .ttsPlay(
            sentence: sentence, type: "reply", audioSeconds: 1.5, playedSeconds: 1.5, cancelled: false))
    }

    @Test("only engine.start and the timing kinds are kept, each line tagged with the run")
    func keepsTimingOnly() throws {
        let url = tempURL()
        let sink = SpeechTimingSink(url: url, run: "run-a")
        sink.write(Self.start)
        sink.write(RecordedEvent(t: 0.5, at: Self.at, kind: .raw("stt FINAL what the user said")))
        sink.write(Self.synth(1))
        sink.write(Self.play(1))
        sink.write(RecordedEvent(t: 9, at: Self.at, kind: .engineStop))
        sink.close()

        let written = try lines(url)
        #expect(written.map { $0["kind"] as? String } == ["engine.start", "tts.synth", "tts.play"])
        #expect(written.allSatisfy { $0["run"] as? String == "run-a" })
        #expect(try String(contentsOf: url, encoding: .utf8).contains("what the user said") == false)
    }

    @Test("a run that never spoke leaves nothing behind, not even its engine.start or an empty file")
    func silentRunWritesNothing() {
        let url = tempURL()
        let sink = SpeechTimingSink(url: url, run: "quiet")
        sink.write(Self.start)
        sink.write(RecordedEvent(t: 4, at: Self.at, kind: .engineStop))
        sink.close()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("a history file that cannot be opened costs the session nothing: writes are dropped, not raised")
    func unopenableFileIsHarmless() throws {
        // The parent "directory" is a regular file, so neither the folder nor
        // the file can be created.
        let blocker = tempURL().deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: blocker)
        let sink = SpeechTimingSink(url: blocker.appendingPathComponent("speech-timing.jsonl"), run: "r")
        sink.write(Self.start)
        sink.write(Self.synth(1))
        sink.write(Self.play(1))
        sink.close()
        #expect(try Data(contentsOf: blocker) == Data("not a folder".utf8))
    }

    @Test("each line still decodes as the RecordedEvent it was, so natter trace can read the file")
    func linesDecodeAsEvents() throws {
        let url = tempURL()
        let sink = SpeechTimingSink(url: url, run: "run-a")
        for event in [Self.start, Self.synth(1), Self.play(1)] { sink.write(event) }
        sink.close()
        let decoder = JSONLSink.makeDecoder()
        let decoded = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { try decoder.decode(RecordedEvent.self, from: Data($0.utf8)) }
        #expect(decoded == [Self.start, Self.synth(1), Self.play(1)])
    }

    @Test("two runs appending to one file at once keep every line whole, and a later run appends after both")
    func concurrentRunsAppend() throws {
        let url = tempURL()
        // Both open before either writes, the way the GUI app and a CLI session
        // can both hold the file. A sink that seeks to the end once, at open,
        // would have both writing at offset 0 and overwriting each other.
        let app = SpeechTimingSink(url: url, run: "app")
        let cli = SpeechTimingSink(url: url, run: "cli")
        app.write(Self.start)
        cli.write(Self.start)
        for sentence in 1...20 {
            app.write(Self.synth(sentence))
            cli.write(Self.synth(sentence))
            app.write(Self.play(sentence))
            cli.write(Self.play(sentence))
        }
        app.close()
        cli.close()
        let later = SpeechTimingSink(url: url, run: "later")
        later.write(Self.start)
        later.write(Self.synth(1))
        later.close()

        let written = try lines(url)
        let perRun = Dictionary(grouping: written) { $0["run"] as? String ?? "?" }.mapValues(\.count)
        #expect(perRun == ["app": 41, "cli": 41, "later": 2])
        #expect(written.last?["run"] as? String == "later")
    }
}
