import Foundation
import NatterAgent
import NatterConversation
import NatterServer
import NatterTestSupport
import Synchronization
import Testing

/// Which agent session `SessionServer.launchHarness` resumes (natter#165).
///
/// The host relaunches the harness on the same server — Stop then Start, or Start
/// after the agent died — so the id a launch resumes has to be read at launch time.
/// Field evidence for the bug these pin: session `ed69a93f`, engine stop, engine
/// start, and the next SEND ran in a fresh session `e649985a`, because the factory
/// had captured the conversation's construction-time id, which for a chat begun
/// that app run was nil.
struct HarnessLaunchResumeTests {
    private static let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// A server whose factory records the resume id of every launch, in order, and
    /// hands back a fresh `ScriptedHarness` each time (a shut-down one has finished
    /// its event stream, exactly like a dead `claude`).
    private final class Launches: Sendable {
        private let ids = Mutex<[String?]>([])
        var resumed: [String?] { ids.withLock { $0 } }

        func server(seed: String?) -> SessionServer {
            SessionServer(
                conversation: ConversationState(),
                resumeSessionID: seed,
                harnessFactory: { [self] resumeSessionID in
                    ids.withLock { $0.append(resumeSessionID) }
                    return ScriptedHarness { _, _ in [] }
                })
        }
    }

    /// What the host does with the harness's init event: one reducer pass.
    private func ready(_ session: String, on server: SessionServer) {
        _ = server.handle(
            .harness(.ready(session: session, model: nil),
                     speech: SpeechFacts(epoch: 0, speaking: false)),
            now: Self.t0)
    }

    @Test("a relaunch resumes the session the previous launch reported, for a conversation begun on this server")
    func relaunchResumesLiveSession() throws {
        let launches = Launches()
        let server = launches.server(seed: nil)
        _ = try server.launchHarness()
        ready("S1", on: server)
        server.shutdownHarness()
        _ = try server.launchHarness()
        #expect(launches.resumed == [nil, "S1"])
    }

    @Test("the first launch resumes the session the server was seeded with")
    func firstLaunchResumesSeed() throws {
        let launches = Launches()
        let server = launches.server(seed: "R0")
        _ = try server.launchHarness()
        #expect(launches.resumed == ["R0"])
    }

    @Test("once the harness has reported a session, a relaunch resumes it rather than the seed")
    func liveSessionWinsOverSeed() throws {
        let launches = Launches()
        let server = launches.server(seed: "R0")
        _ = try server.launchHarness()
        ready("S2", on: server)
        server.shutdownHarness()
        _ = try server.launchHarness()
        #expect(launches.resumed == ["R0", "S2"])
    }
}
