import Foundation
import NatterSupport
import Testing

struct ManualClockTests {
    @Test("a manual clock does not move on its own")
    func staysPut() {
        let clock = ManualClock()
        let first = clock.now
        Thread.sleep(forTimeInterval: 0.01)
        #expect(clock.now == first)
        #expect(first == Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test("advance(by:) and set(_:) move it exactly")
    func advancesExactly() {
        let clock = ManualClock()
        clock.advance(by: 16.04)
        #expect(clock.now == Date(timeIntervalSinceReferenceDate: 16.04))
        clock.set(Date(timeIntervalSinceReferenceDate: 100))
        #expect(clock.now == Date(timeIntervalSinceReferenceDate: 100))
        clock.advance(by: -1)
        #expect(clock.now == Date(timeIntervalSinceReferenceDate: 99))
    }

    @Test("it can be read through the protocol, synchronously")
    func readThroughProtocol() {
        let clock: any EngineClock = ManualClock(now: Date(timeIntervalSinceReferenceDate: 7))
        #expect(clock.now == Date(timeIntervalSinceReferenceDate: 7))
    }
}

struct SystemClockTests {
    @Test("the system clock tracks the wall clock")
    func tracksWall() {
        let before = Date()
        let now = SystemClock().now
        let after = Date()
        #expect(before <= now && now <= after)
    }
}
