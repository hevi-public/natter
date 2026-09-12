import Foundation
import NatterCues
import NatterTestSupport
import Synchronization
import Testing

/// `RecordingCuePlayer` is the `CuePlayer` a replay/characterization test
/// hands the engine on a machine with no speaker: it must record every call
/// in order, and never actually touch NSSound.
struct RecordingCuePlayerTests {
    @Test("play() records every cue in call order")
    func recordsInOrder() {
        let player = RecordingCuePlayer()
        player.play(.session(.ready))
        player.play(.turn(.sent))
        player.play(.approval(.requested))
        player.play(.approval(.granted))

        let played = player.played.map(\.cue)
        // Cue and its nested enums are not Equatable (plan §3 moves them
        // verbatim); compare through the same `sound(for:)` table the
        // characterization test pins, which is enough to tell the four
        // calls apart and confirms the order.
        let names = played.map { Earcons.sound(for: $0).name }
        #expect(names == ["Bottle", "Pop", "Submarine", "Glass"])
    }

    @Test("play() timestamps each recording with the injected clock")
    func timestampsWithInjectedClock() {
        let now = Mutex(Date(timeIntervalSince1970: 1000))
        let player = RecordingCuePlayer(now: { now.withLock { $0 } })
        player.play(.turn(.sent))
        now.withLock { $0 = $0.addingTimeInterval(5) }
        player.play(.turn(.replyDone))

        #expect(player.played.map(\.at) == [
            Date(timeIntervalSince1970: 1000),
            Date(timeIntervalSince1970: 1005),
        ])
    }

    @Test("stopWorking() records the call and returns the configured outcome")
    func stopWorkingRecordsAndReports() {
        let player = RecordingCuePlayer(stopWorkingOutcome: { .cut })
        #expect(player.stopWorkingCalls.isEmpty)

        let outcome = player.stopWorking()

        #expect(outcome == .cut)
        #expect(player.stopWorkingCalls.count == 1)
    }

    @Test("stopWorking() defaults to .none, matching a player that never sounded a working cue")
    func stopWorkingDefaultsToNone() {
        let player = RecordingCuePlayer()
        #expect(player.stopWorking() == .none)
    }
}
