import Foundation

// MARK: - the audio lease, wire half (plan §1.5, target-architecture §D.3)
//
// PR 6.1. `LeaseTable` itself is server-side (NatterServer); these are the
// values it hands out and broadcasts.
//
// The rules these types exist to make expressible, from the vault via §D.3:
// claims are EXPLICIT and never inferred; a claim against a live lease is
// refused unless `takeover` is set (which means a user gesture on the claiming
// device); on expiry the role becomes FREE and is broadcast — the server never
// auto-assigns a microphone; the former holder closes its gate, stops playback
// and bumps its speech epoch on `leaseRevoked`. A lone client claims on start
// and behaves exactly as today.
//
// One deviation from §D.3: `renewEvery` is a `TimeInterval`, not a `Duration`.
// Every other interval in this package is a `TimeInterval` (`CueTimings`,
// `ChatConfig.pauseSeconds`, `AnnouncementEcho.window` — the client's echo
// guard in `VoiceClient.approvalAnswer`), and a
// single `Duration` on the wire would be the only one — with a two-field
// `{seconds, attoseconds}` JSON encoding to go with it.

/// A request for a role. `ttl` is how long the grant should last; the holder
/// renews every `LeaseGrant.renewEvery` to keep it.
public struct LeaseClaim: Codable, Sendable, Equatable {
    public let role: ClientRole
    public let ttl: TimeInterval
    /// Take the role from a live holder. Only ever set from a user gesture on the
    /// claiming device — a client that sets it because its claim was refused
    /// would be exactly the microphone stealing §D.3 forbids.
    public let takeover: Bool

    public init(role: ClientRole, ttl: TimeInterval, takeover: Bool = false) {
        self.role = role
        self.ttl = ttl
        self.takeover = takeover
    }
}

/// Who holds a role, as other clients are told about it.
public struct LeaseHolder: Codable, Sendable, Equatable {
    public let clientID: ClientID
    public let displayName: String
    public let since: Date

    public init(clientID: ClientID, displayName: String, since: Date) {
        self.clientID = clientID
        self.displayName = displayName
        self.since = since
    }
}

/// A granted lease. The token is the holder's proof: renew and release take it,
/// so a stale client cannot release the lease its successor now holds.
public struct LeaseGrant: Codable, Sendable, Equatable {
    public let role: ClientRole
    public let token: LeaseToken
    public let holder: ClientID
    public let grantedAt: Date
    public let expiresAt: Date
    /// How often the holder should renew. A third of the TTL, so two lost
    /// renewals are survivable.
    public let renewEvery: TimeInterval

    public init(
        role: ClientRole, token: LeaseToken, holder: ClientID,
        grantedAt: Date, expiresAt: Date, renewEvery: TimeInterval
    ) {
        self.role = role
        self.token = token
        self.holder = holder
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.renewEvery = renewEvery
    }
}

/// Why a holder lost a role. Every case is a thing the former holder must react
/// to by closing its mic gate, stopping playback and bumping its speech epoch.
public enum LeaseRevoked: Codable, Sendable, Equatable {
    case expired
    case takenOver(by: LeaseHolder)
    case released
}
