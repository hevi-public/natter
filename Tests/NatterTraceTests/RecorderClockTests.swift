import Foundation
import NatterSupport
import NatterTrace
import Testing

/// With a manual clock the recorder's stamps are exact, which is what lets a
/// replay test assert a cue at 45.00 rather than "about 45".
struct RecorderClockTests {
    @Test("stamps are exact when the recorder and the clock share an epoch")
    func exactStamps() {
        let clock = ManualClock()
        let sink = InMemorySink()
        let recorder = FlightRecorder(epoch: clock.now, sinks: [sink])
        recorder.record(.engineStart(capability: "full", tts: "apple", aecRequested: false, thinkCueScale: 1.0),
                        at: clock.now)
        clock.advance(by: 16.04)
        recorder.record(.raw("perm ASK Bash [a1b2c3d4] touch permission-probe.tmp"), at: clock.now)
        clock.advance(by: 28.96)
        recorder.record(.engineStop, at: clock.now)

        #expect(sink.events.map(\.t) == [0, 16.04, 45.0])
        #expect(sink.events.map(FlightRecorder.legacyLine(for:)) == [
            "    0.00 === engine start capability=full tts=apple aecRequested=false\n",
            "   16.04 perm ASK Bash [a1b2c3d4] touch permission-probe.tmp\n",
            "   45.00 === engine stop\n",
        ])
    }

    @Test("a manual tick source stamped from the same clock gives zero consumer lag")
    func tickStampsAgreeWithClock() {
        let clock = ManualClock()
        let ticks = ManualTickSource()
        let sink = InMemorySink()
        let recorder = FlightRecorder(epoch: clock.now, sinks: [sink])
        let handle = ticks.start(interval: 0.25) { produced in
            // What the engine's tick handler computes: now - produced.
            recorder.record(.raw("lag \(clock.now.timeIntervalSince(produced))"), at: clock.now)
        }
        clock.advance(by: 0.25)
        ticks.fire(at: clock.now)
        handle.cancel()
        #expect(sink.events.map(\.kind) == [.raw("lag 0.0")])
        #expect(sink.events.map(\.t) == [0.25])
    }
}
