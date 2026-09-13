import Foundation

// MARK: - transport (plan §1.3, target-architecture §B.6, ADR 0003)
//
// PR 6.2. Three protocols and one implementation: `InProcessLink`, two
// `AsyncStream`s through the JSON codec. The codec is the point — ADR 0003:
// "two `AsyncStream`s through the JSON codec, so a type that is not wire-safe
// fails here, today, not when the socket transport arrives."
//
// A future `WebSocketClientTransport` (URLSessionWebSocketTask over Tailscale)
// and `WebSocketListener` implement the same three protocols; NatterClient and
// NatterServer never name a concrete transport.

public struct ConnectionID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

public enum ConnectionState: Sendable, Equatable {
    case connecting, connected
    case disconnected(reason: String)
}

/// The client's end of the link.
public protocol ClientTransport: Sendable {
    var inbound: AsyncStream<ServerEnvelope> { get }
    var state: AsyncStream<ConnectionState> { get }
    func send(_ envelope: ClientEnvelope) async throws
    func close() async
}

/// The server's end of one client's link.
public protocol ServerConnection: AnyObject, Sendable {
    var id: ConnectionID { get }
    var inbound: AsyncStream<ClientEnvelope> { get }
    func send(_ envelope: ServerEnvelope) async throws
    func close() async
}

/// Where connections arrive. A `natterd` is `NatterServer` plus one of these.
public protocol ServerListener: Sendable {
    var connections: AsyncStream<any ServerConnection> { get }
}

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
    /// A connected pair with no listener, for a host that wires both ends itself
    /// — which is what the in-process app is (ADR 0003: one `SessionServer`, one
    /// `VoiceClient`, one link, all on the façade's executor).
    public static func pair(
        codec: WireCodec = .json
    ) -> (client: InProcessClientTransport, server: InProcessServerConnection) {
        let (toClient, toClientOut) = AsyncStream<ServerEnvelope>.makeStream()
        let (toServer, toServerOut) = AsyncStream<ClientEnvelope>.makeStream()
        let (states, statesOut) = AsyncStream<ConnectionState>.makeStream()
        let id = ConnectionID()
        let client = InProcessClientTransport(
            inbound: toClient, state: states, statesOut: statesOut,
            toServer: toServerOut, codec: codec)
        let server = InProcessServerConnection(
            id: id, inbound: toServer, toClient: toClientOut, codec: codec)
        statesOut.yield(.connected)
        return (client, server)
    }

    /// Connects to a listener, which yields the server end as a connection.
    public static func connect(
        to listener: InProcessListener, codec: WireCodec = .json
    ) -> InProcessClientTransport {
        let (client, server) = pair(codec: codec)
        listener.accept(server)
        return client
    }
}

public final class InProcessListener: ServerListener {
    public let connections: AsyncStream<any ServerConnection>
    private let out: AsyncStream<any ServerConnection>.Continuation

    public init() {
        (connections, out) = AsyncStream<any ServerConnection>.makeStream()
    }

    func accept(_ connection: any ServerConnection) { out.yield(connection) }

    public func close() { out.finish() }
}

public final class InProcessClientTransport: ClientTransport {
    public let inbound: AsyncStream<ServerEnvelope>
    public let state: AsyncStream<ConnectionState>
    private let statesOut: AsyncStream<ConnectionState>.Continuation
    private let toServer: AsyncStream<ClientEnvelope>.Continuation
    private let codec: WireCodec

    init(
        inbound: AsyncStream<ServerEnvelope>, state: AsyncStream<ConnectionState>,
        statesOut: AsyncStream<ConnectionState>.Continuation,
        toServer: AsyncStream<ClientEnvelope>.Continuation, codec: WireCodec
    ) {
        self.inbound = inbound
        self.state = state
        self.statesOut = statesOut
        self.toServer = toServer
        self.codec = codec
    }

    /// `async throws` to satisfy the protocol a socket will need; the body is
    /// synchronous, because in process there is nothing to wait for. ADR 0003
    /// needs exactly that: a send from the engine's event loop must not suspend.
    public func send(_ envelope: ClientEnvelope) async throws {
        toServer.yield(try roundTrip(envelope))
    }

    /// The same send without the `async` ceremony, for a caller on the same
    /// executor as the peer. This is what keeps `ChatEngine.handle` free of
    /// `await` (hazard G2) while the envelope still passes through the codec.
    public func sendNow(_ envelope: ClientEnvelope) throws {
        toServer.yield(try roundTrip(envelope))
    }

    private func roundTrip(_ envelope: ClientEnvelope) throws -> ClientEnvelope {
        try codec.decodeClient(try codec.encode(envelope))
    }

    public func close() async {
        statesOut.yield(.disconnected(reason: "closed by the client"))
        statesOut.finish()
        toServer.finish()
    }
}

public final class InProcessServerConnection: ServerConnection {
    public let id: ConnectionID
    public let inbound: AsyncStream<ClientEnvelope>
    private let toClient: AsyncStream<ServerEnvelope>.Continuation
    private let codec: WireCodec

    init(
        id: ConnectionID, inbound: AsyncStream<ClientEnvelope>,
        toClient: AsyncStream<ServerEnvelope>.Continuation, codec: WireCodec
    ) {
        self.id = id
        self.inbound = inbound
        self.toClient = toClient
        self.codec = codec
    }

    public func send(_ envelope: ServerEnvelope) async throws {
        toClient.yield(try roundTrip(envelope))
    }

    /// See `InProcessClientTransport.sendNow`.
    public func sendNow(_ envelope: ServerEnvelope) throws {
        toClient.yield(try roundTrip(envelope))
    }

    private func roundTrip(_ envelope: ServerEnvelope) throws -> ServerEnvelope {
        try codec.decodeServer(try codec.encode(envelope))
    }

    public func close() async { toClient.finish() }
}
