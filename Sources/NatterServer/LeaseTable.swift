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
///   them;
/// - expiry frees the role — it is never reassigned here, because "the server
///   never auto-assigns a microphone";
/// - renew extends, and only for the exact token;
/// - release frees, and only for the exact token.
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

    // MARK: keeping and giving up

    /// Extends the holder's lease by its original TTL. nil for a token that is not
    /// the current one, or for a lease that has already expired — a renewal after
    /// expiry would resurrect a role the server has already announced as free.
    public mutating func renew(_ token: LeaseToken, now: Date) -> LeaseGrant? {
        guard let role = role(of: token), var entry = entries[role],
              entry.grant.expiresAt > now else { return nil }
        entry.grant = LeaseGrant(
            role: role,
            token: token,
            holder: entry.grant.holder,
            grantedAt: entry.grant.grantedAt,
            expiresAt: now.addingTimeInterval(entry.ttl),
            renewEvery: entry.grant.renewEvery)
        entries[role] = entry
        return entry.grant
    }

    /// Gives the role up. Returns the client that held it, or nil for a token that
    /// is not the current one — so a stale client cannot release the lease its
    /// successor now holds.
    public mutating func release(_ token: LeaseToken) -> ClientID? {
        guard let role = role(of: token), let entry = entries[role] else { return nil }
        entries[role] = nil
        return entry.holder.clientID
    }

    /// Drops everything that has run out, returning who lost what so the server can
    /// tell them and broadcast that the role is free. Called from the server's
    /// coarse tick.
    public mutating func expire(now: Date) -> [(role: ClientRole, holder: LeaseHolder)] {
        var lost: [(role: ClientRole, holder: LeaseHolder)] = []
        for (role, entry) in entries where entry.grant.expiresAt <= now {
            lost.append((role, entry.holder))
            entries[role] = nil
        }
        return lost.sorted { $0.role.rawValue < $1.role.rawValue }
    }

    // MARK: reading

    public func holder(of role: ClientRole) -> LeaseHolder? { entries[role]?.holder }

    public func grant(for role: ClientRole) -> LeaseGrant? { entries[role]?.grant }

    /// Does this client hold this role? Deliberately takes no `now`, matching
    /// §D.3: expiry is driven by `expire(now:)` from the server's tick, so that
    /// "is the lease live" has one answer at a time rather than one per caller's
    /// clock read.
    public func holds(_ client: ClientID, _ role: ClientRole) -> Bool {
        entries[role]?.holder.clientID == client
    }

    /// Which role this token currently grants, nil for a stale one.
    public func role(of token: LeaseToken) -> ClientRole? {
        entries.first { $0.value.grant.token == token }?.key
    }
}
