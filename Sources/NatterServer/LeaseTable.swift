import Foundation
import NatterProtocol

// LeaseTable — the audio lease, server half (plan §1.5, target-architecture §D.3).
// PR 6.1.
//
// A value type with `mutating` steps taking `now`, like every other reducer in
// this package: no clock, no actor, no I/O, so the rules below are a transition
// table a test can walk rather than a timing experiment.

/// Who holds which role, and until when.
///
/// The rules, each from §D.3 and each one row of `LeaseTableTests`:
/// - one holder per role, ever;
/// - a claim against a LIVE lease is refused unless `takeover` is set;
/// - a takeover displaces the holder and says who it was, so the server can tell
///   them.
///
/// `renew`, `release` and the coarse `expire` tick — all real §D.3 rules for a
/// second device — were removed 2026-09-17 (owner review of PR #130, natter#TBD)
/// as unreachable: today's single in-process client claims once, at start, with
/// a TTL longer than any session (`SessionServer.Options.audioLeaseTTL`), and
/// nothing ever renews, releases or lets one expire. They return when a second
/// client needs them; `claim`, `holds` and `holder(of:)` — everything
/// `VoiceSession.leaseAudioToAnotherClient`'s security test exercises — are
/// unaffected.
public struct LeaseTable: Sendable {
    public enum ClaimResult: Sendable, Equatable {
        /// `displacing` is the holder this claim took the role from — nil unless
        /// the claim was a takeover of a live lease. The server broadcasts
        /// `leaseRevoked(.takenOver(by:))` to them.
        case granted(LeaseGrant, displacing: LeaseHolder?)
        /// Refused: somebody else holds it and the claim did not ask to take over.
        case held(by: LeaseHolder)
    }

    private struct Entry {
        var grant: LeaseGrant
        var holder: LeaseHolder
        var ttl: TimeInterval
    }

    private var entries: [ClientRole: Entry] = [:]

    public init() {}

    // MARK: claiming

    public mutating func claim(
        _ claim: LeaseClaim, from client: ClientID, name: String, now: Date
    ) -> ClaimResult {
        var displaced: LeaseHolder?
        // `since` is the moment THIS holder took the role, so a re-claim by the
        // same client keeps the original — "holding the mic since 14:02" should not
        // jump forward because a reconnect re-claimed.
        var since = now
        if let existing = entries[claim.role], existing.grant.expiresAt > now {
            // Re-claiming your own live lease is not a takeover: it is the same
            // device saying so again (a reconnect that lost its token), and
            // refusing it would strand the role until expiry.
            if existing.holder.clientID == client {
                since = existing.holder.since
            } else {
                guard claim.takeover else { return .held(by: existing.holder) }
                displaced = existing.holder
            }
        }
        let grant = LeaseGrant(
            role: claim.role,
            token: LeaseToken(),
            holder: client,
            grantedAt: now,
            expiresAt: now.addingTimeInterval(claim.ttl),
            renewEvery: claim.ttl / 3)
        entries[claim.role] = Entry(
            grant: grant,
            holder: LeaseHolder(clientID: client, displayName: name, since: since),
            ttl: claim.ttl)
        return .granted(grant, displacing: displaced)
    }

    // MARK: reading

    public func holder(of role: ClientRole) -> LeaseHolder? { entries[role]?.holder }

    public func grant(for role: ClientRole) -> LeaseGrant? { entries[role]?.grant }

    /// Does this client hold this role? Deliberately takes no `now`: with renew,
    /// release and the coarse expiry tick gone (2026-09-17, unreachable with
    /// today's single in-process client — natter#TBD), a lease this table grants
    /// lives for the length of the process, so "is the lease live" has one
    /// answer without a clock read at all. `holdsAudio`'s own doc in
    /// `SessionServer` still calls this out as the read path.
    public func holds(_ client: ClientID, _ role: ClientRole) -> Bool {
        entries[role]?.holder.clientID == client
    }
}
