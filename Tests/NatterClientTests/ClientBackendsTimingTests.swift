import NatterClient
import Testing

/// natter#191: which backends may write the always-on speech-timing history.
/// The flag is the client's; `SpeechTimingHistoryGateTests`
/// (NatterCompositionTests) pins that the host honours it.
struct ClientBackendsTimingTests {
    @Test("live backends record speech timing; headless ones, whose synthesizer invents its latency, do not")
    func onlyLiveRecords() {
        #expect(ClientBackends.live.recordsSpeechTiming)
        #expect(!ClientBackends.headless.recordsSpeechTiming)
    }
}
