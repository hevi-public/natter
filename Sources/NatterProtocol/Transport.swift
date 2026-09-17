import Foundation
import NatterSupport

// MARK: - transport (plan §1.3, target-architecture §B.6, ADR 0003)
//
// PR 6.2 shipped three protocols (`ClientTransport`, `ServerConnection`,
// `ServerListener`) and an async `InProcessLink` implementation of them, ahead
// of a socket transport that would need them. Removed 2026-09-17 (issue
// review of PR #130, natter#TBD): nothing ever constructed a second transport,
// so the protocols had exactly one conformer and it was never reached through
// the protocol type; `grep -rn` for `ConnectionID\|ConnectionState\|
// ClientTransport\|ServerConnection\|ServerListener` outside this file (before
// the removal) found only tests of the async family itself and doc mentions.
// `SynchronousInProcessLink` below is what actually runs — see ADR 0003's
// "As implemented 2026-09-17" note. When a socket transport is built, the
// three protocols and their async `InProcessLink` conformer are the shape to
// reintroduce, verified this time by a second conformer rather than a
// single-implementation abstraction.

/// JSON lines (§B.6). `secondsSince1970` because `Date` is encoded as a
/// `Double` by it and therefore round-trips exactly — the same choice the
/// protocol's golden fixtures are pinned with, so what a test reads is what a
/// peer receives.
public struct WireCodec: Sendable {
    public static let json = WireCodec()

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
    }

    public func encode(_ envelope: ClientEnvelope) throws -> Data { try encoder.encode(envelope) }
    public func encode(_ envelope: ServerEnvelope) throws -> Data { try encoder.encode(envelope) }

    public func decodeClient(_ data: Data) throws -> ClientEnvelope {
        try decoder.decode(ClientEnvelope.self, from: data)
    }

    public func decodeServer(_ data: Data) throws -> ServerEnvelope {
        try decoder.decode(ServerEnvelope.self, from: data)
    }
}

// MARK: - in process

/// Both ends in one process, every envelope still through the codec.
public enum InProcessLink {
    /// The link ADR 0003 actually describes: both peers on ONE executor, so an
    /// envelope crosses inside the caller's own call rather than through a task.
    ///
    /// PR 6.3. The removed async `pair()` delivered through an `AsyncStream`,
    /// which means a consuming task, which means the peer sees the envelope one
    /// hop LATER — measured in PR 6.2 as the client's view lagging the server by
    /// an event on every turn (three divergence reports per turn on the headless
    /// probe). With the client's projection now the source of truth for what the
    /// app shows, that lag would be a frame published before the event that
    /// caused it had been applied. So delivery is a hand-off into a queue the
    /// peer drains synchronously, in the same `handle`.
    ///
    /// The codec stays in the path, which is the whole point of shipping the
    /// in-process link first: a type that is not wire-safe fails here, today.
    public static func synchronous(codec: WireCodec = .json) -> SynchronousInProcessLink {
        SynchronousInProcessLink(codec: codec)
    }
}

/// Two queues and a codec: the in-process link with no tasks in it.
///
/// Not a `ClientTransport`/`ServerConnection` (the async, socket-shaped
/// protocols removed 2026-09-17 as unreachable — see the note at the top of
/// this file). Those described a transport that can SUSPEND — `send` is
/// `async throws` and `inbound` is a stream a task consumes — and the one
/// property this type exists to have is that neither peer ever suspends or
/// schedules anything to reach the other. A socket transport implementing
/// those protocols is still the shape a future network hop takes; this is what
/// ADR 0003 confines to one executor until then.
///
/// Lock-protected rather than executor-trusting (`LockedBox`, the same choice as
/// `ChatEngine.eventBox`): the server fans out through a `@Sendable` closure and a
/// queue that assumed its caller was the host's executor would be a comment
/// instead of a guarantee.
public final class SynchronousInProcessLink: Sendable {
    private let codec: WireCodec
    private let toClient = LockedBox<[ServerEnvelope]>([])
    private let toServer = LockedBox<[ClientEnvelope]>([])

    init(codec: WireCodec) { self.codec = codec }

    /// Server → client, through the codec. Never suspends; nothing is scheduled.
    public func deliverToClient(_ envelope: ServerEnvelope) throws {
        let decoded = try codec.decodeServer(try codec.encode(envelope))
        toClient.mutate { $0.append(decoded) }
    }

    /// Everything delivered since the last call, oldest first.
    public func takeToClient() -> [ServerEnvelope] {
        toClient.mutate { queued in
            let all = queued
            queued.removeAll()
            return all
        }
    }

    /// Client → server, through the codec.
    public func deliverToServer(_ envelope: ClientEnvelope) throws {
        let decoded = try codec.decodeClient(try codec.encode(envelope))
        toServer.mutate { $0.append(decoded) }
    }

    public func takeToServer() -> [ClientEnvelope] {
        toServer.mutate { queued in
            let all = queued
            queued.removeAll()
            return all
        }
    }

    /// Both directions empty — teardown, and a restart's clean slate.
    public func reset() {
        toClient.set([])
        toServer.set([])
    }

    /// For the host's own assertions and for tests: is anything waiting?
    public var isEmpty: Bool { toClient.get().isEmpty && toServer.get().isEmpty }
}
