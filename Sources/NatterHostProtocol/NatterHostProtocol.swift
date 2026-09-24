/// App layer, device-local. The messages a frontend in another process (the
/// Rust/GPUI one under `gpui/`) exchanges with `NatterHost` over a pair of
/// anonymous pipes, one JSON value per line: `HostMessage` out of the host,
/// `HostCommand` into it. ADR 0015 is the reasoning.
///
/// This is NOT the wire (`NatterProtocol`, ADR 0001). It carries facts about
/// the device holding the audio — whether the mic is open, the partial
/// transcript — which the wire deliberately never does, so it must never be
/// put on a network socket or merged into `ServerMessage`/`ClientMessage`.
///
/// Depends on the shared leaves only: the payloads reuse NatterProtocol's
/// value types (`ChatStatus`, `ChatTurn`, `MicMode`, …) so both protocols
/// speak one JSON dialect, and everything that needs a server or client
/// module (the approval card's wording, the view state) is computed by the
/// host and arrives here as plain values.
public enum NatterHostProtocolModule {
    public static let version = 1
}
