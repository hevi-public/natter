import Foundation
import NatterTrace
import Testing

struct InMemorySinkTests {
    @Test("events come back in the order they were written")
    func preservesWriteOrder() {
        let sink = InMemorySink()
        let recorder = FlightRecorder(epoch: Date(timeIntervalSinceReferenceDate: 0), sinks: [sink])
        for i in 0..<50 {
            recorder.record(.raw("line \(i)"), at: Date(timeIntervalSinceReferenceDate: Double(i)))
        }
        #expect(sink.events.map(\.t) == (0..<50).map(Double.init))
        #expect(sink.events.map(\.kind) == (0..<50).map { .raw("line \($0)") })
    }

    @Test("concurrent writers lose nothing")
    func concurrentWritesAllLand() async {
        let sink = InMemorySink()
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<200 {
                        sink.write(RecordedEvent(t: Double(i), at: Date(), kind: .raw("w\(worker) \(i)")))
                    }
                }
            }
        }
        #expect(sink.events.count == 1_600)
        #expect(Set(sink.events.map(\.kind)).count == 1_600)
    }

    @Test("close is observable and does not drop earlier events")
    func closeIsObservable() {
        let sink = InMemorySink()
        sink.write(RecordedEvent(t: 0, at: Date(), kind: .raw("a")))
        #expect(!sink.isClosed)
        sink.close()
        #expect(sink.isClosed)
        #expect(sink.events.count == 1)
    }
}

struct MultiSinkTests {
    @Test("every event reaches every sink, and close fans out too")
    func fanOut() {
        let a = InMemorySink()
        let b = InMemorySink()
        let multi = MultiSink([a, b])
        let recorder = FlightRecorder(epoch: Date(timeIntervalSinceReferenceDate: 0), sinks: [multi])
        let e = recorder.record(.raw("x"), at: Date(timeIntervalSinceReferenceDate: 2.5))
        recorder.close()
        #expect(a.events == [e])
        #expect(b.events == [e])
        #expect(a.isClosed && b.isClosed)
    }
}
