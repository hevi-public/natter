import Foundation
import NatterAgent
import NatterConversation
import NatterProtocol
@testable import NatterServer
import Testing

/// natter#140: `SessionServer.handle` takes a `HostEvent`, which has every
/// `ConversationEvent` case except `.decision`, so a person's answer can reach the
/// reducer only through `receive`. The mirror is written out by hand, so this pins
/// that each case reaches the reducer as the event of the same name with every
/// payload intact.
///
/// The behaviour suites catch most wrong mappings too. Checked by mutation on
/// 2026-09-26: `.bargeIn` mapped to `.continuation`, `.continuation` mapped to
/// `.bargeIn`, and a garbled `.send` each fail between 2 and 24 of them. But a
/// `.narrated` that drops its phrase failed none, because no test machine runs the
/// on-device narrator, so the phrase is always nil there. A dropped payload that is
/// never read at all is already a build error (warnings are errors in this module).
struct HostEventTests {
    private let facts = SpeechFacts(epoch: 7, speaking: true)

    @Test("every host event reaches the reducer as the event of the same name, payload intact")
    func mapsOneForOne() {
        if case .harness(.delta(let text), let speech) =
            SessionServer.HostEvent.harness(.delta("hi"), speech: facts).conversationEvent {
            #expect(text == "hi")
            #expect(speech == facts)
        } else {
            Issue.record(".harness did not map to .harness(.delta)")
        }

        let exchange = ExchangeID()
        for origin: TurnOrigin? in [nil, .typed, .spoken] {
            if case .send(let utterance, let exchangeID, let speech, let mapped) =
                SessionServer.HostEvent.send(
                    utterance: "tidy up", exchangeID: exchange, speech: facts,
                    origin: origin).conversationEvent {
                #expect(utterance == "tidy up")
                #expect(exchangeID == exchange)
                #expect(speech == facts)
                #expect(mapped == origin, "the origin reaches the reducer as it was given")
            } else {
                Issue.record(".send did not map to .send")
            }
        }

        if case .bargeIn(let cause, let speech) =
            SessionServer.HostEvent.bargeIn(cause: "speech", speech: facts).conversationEvent {
            #expect(cause == "speech")
            #expect(speech == facts)
        } else {
            Issue.record(".bargeIn did not map to .bargeIn")
        }

        if case .continuation(let cause, let restoringSegments) =
            SessionServer.HostEvent.continuation(cause: "energy", restoringSegments: 3)
                .conversationEvent {
            #expect(cause == "energy")
            #expect(restoringSegments == 3)
        } else {
            Issue.record(".continuation did not map to .continuation")
        }

        if case .narrated(let requestID, let phrase) =
            SessionServer.HostEvent.narrated(requestID: "req-1", phrase: "tidy the build")
                .conversationEvent {
            #expect(requestID == "req-1")
            #expect(phrase == "tidy the build")
        } else {
            Issue.record(".narrated did not map to .narrated")
        }
    }
}
