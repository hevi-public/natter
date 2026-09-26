import Foundation
import NatterTestSupport
import NatterTrace
import Testing

/// natter#191's two kinds. Unlike the engine-lifecycle family these replace no
/// legacy line, so the literals below are the format's first definition rather
/// than a copy of an older one. What they must keep doing is round-trip: the
/// always-on prose log is where a GUI session's timing lands by default, and
/// `natter trace convert-legacy` is how it comes back typed.
struct SpeechTimingKindTests {
    private static let synth = EventKind.ttsSynth(
        sentence: 3, type: "reply", voice: "af_heart", characters: 42, words: 8,
        seconds: 0.842, outcome: "rendered")
    private static let synthUnnamedVoice = EventKind.ttsSynth(
        sentence: 1, type: "announcement", voice: nil, characters: 15, words: 3,
        seconds: 1.25, outcome: "superseded")
    private static let play = EventKind.ttsPlay(
        sentence: 3, type: "reply", audioSeconds: 2.46, playedSeconds: 2.5, cancelled: false)
    private static let playCancelled = EventKind.ttsPlay(
        sentence: 4, type: "reply", audioSeconds: 3.1, playedSeconds: 0.4, cancelled: true)

    private static func line(_ kind: EventKind, t: TimeInterval = 12.5) -> String {
        FlightRecorder.legacyLine(for: RecordedEvent(t: t, at: Date(), kind: kind))
    }

    @Test("tts synth renders its sentence, type, outcome, duration and length, then the voice when there is one")
    func synthLines() {
        #expect(Self.line(Self.synth)
            == "   12.50 tts  synth #3 reply rendered 0.842s chars=42 words=8 voice=af_heart\n")
        #expect(Self.line(Self.synthUnnamedVoice)
            == "   12.50 tts  synth #1 announcement superseded 1.250s chars=15 words=3\n")
    }

    @Test("tts play renders the audio's length and the time played, and says when it was cut off")
    func playLines() {
        #expect(Self.line(Self.play) == "   12.50 tts  play #3 reply audio=2.460s played=2.500s\n")
        #expect(Self.line(Self.playCancelled)
            == "   12.50 tts  play #4 reply audio=3.100s played=0.400s (cancelled)\n")
    }

    @Test("neither line starts with a decision prefix, so no replay golden sees them")
    func notDecisions() {
        for kind in [Self.synth, Self.play, Self.playCancelled] {
            let text = String(Self.line(kind).dropFirst(9).dropLast())
            #expect(!DecisionTrace.isDecision(text))
        }
    }

    @Test("both kinds round-trip through JSONL, and a voice the synthesizer could not name is left out rather than written as null")
    func jsonlRoundTrip() throws {
        let at = JSONLSink.millisecondGrid(Date(timeIntervalSince1970: 1_756_204_816.040))
        let events = [Self.synth, Self.synthUnnamedVoice, Self.play, Self.playCancelled]
            .map { RecordedEvent(t: 1.5, at: at, kind: $0) }
        let encoder = JSONLSink.makeEncoder()
        let decoder = JSONLSink.makeDecoder()
        for event in events {
            #expect(try decoder.decode(RecordedEvent.self, from: encoder.encode(event)) == event)
        }
        let synthLine = try String(decoding: encoder.encode(events[0]), as: UTF8.self)
        #expect(synthLine.contains(#""kind":"tts.synth""#))
        #expect(synthLine.contains(#""seconds":0.842"#))
        let unnamedVoiceLine = try String(decoding: encoder.encode(events[1]), as: UTF8.self)
        #expect(!unnamedVoiceLine.contains("voice"))
        let playLine = try String(decoding: encoder.encode(events[3]), as: UTF8.self)
        #expect(playLine.contains(#""kind":"tts.play""#))
        #expect(playLine.contains(#""cancelled":true"#))
    }

    @Test("convert-legacy reads both lines back as the kinds that wrote them")
    func proseRoundTrip() {
        let kinds = [Self.synth, Self.synthUnnamedVoice, Self.play, Self.playCancelled]
        let prose = kinds.map { Self.line($0) }.joined()
        let result = LegacyConverter.convert(prose)
        #expect(result.skippedLines.isEmpty)
        #expect(result.events.map(\.kind) == kinds)
    }

    @Test("a voice id is read to the end of the line, so one with a space in it survives")
    func voiceReadToEndOfLine() {
        let kind = EventKind.ttsSynth(
            sentence: 2, type: "reply", voice: "Zoe (Premium)", characters: 10, words: 2,
            seconds: 0.5, outcome: "rendered")
        #expect(LegacyConverter.convert(Self.line(kind)).events.map(\.kind) == [kind])
    }

    @Test("a tts line that does not fit the shape stays raw rather than half-parsed")
    func malformedStaysRaw() {
        let prose = """
               1.00 tts  synth #x reply rendered 0.500s chars=1 words=1
               2.00 tts  play #1 reply audio=1.0 played=1.000s
            """
        let kinds = LegacyConverter.convert(prose).events.map(\.kind)
        #expect(kinds == [
            .raw("tts  synth #x reply rendered 0.500s chars=1 words=1"),
            .raw("tts  play #1 reply audio=1.0 played=1.000s"),
        ])
    }
}
