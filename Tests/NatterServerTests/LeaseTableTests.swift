import Foundation
import NatterProtocol
import NatterServer
import Testing

/// The rules plan §1.5 and target-architecture §D.3 state, one test each. They
/// are `.security` because the lease is what stops every microphone in the flat
/// from being able to answer an approval out loud (ADR 0010 §3, natter#81).
@Suite(.tags(.security))
struct LeaseTableTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let mac = ClientID(rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let phone = ClientID(rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func claim(ttl: TimeInterval = 15, takeover: Bool = false) -> LeaseClaim {
        LeaseClaim(role: .audio, ttl: ttl, takeover: takeover)
    }

    private func grant(_ result: LeaseTable.ClaimResult) -> LeaseGrant? {
        if case .granted(let grant, _) = result { return grant }
        return nil
    }

    @Test("a claim on a free role is granted, and names one holder")
    func firstClaimIsGranted() throws {
        var table = LeaseTable()
        let result = table.claim(claim(), from: Self.mac, name: "this Mac", now: Self.t0)
        let grant = try #require(self.grant(result))
        #expect(grant.holder == Self.mac)
        #expect(grant.expiresAt == Self.t0.addingTimeInterval(15))
        // Two lost renewals are survivable.
        #expect(grant.renewEvery == 5)
        #expect(table.holds(Self.mac, .audio))
        #expect(!table.holds(Self.phone, .audio))
        #expect(table.holder(of: .audio)?.displayName == "this Mac")
        #expect(table.holder(of: .audio)?.since == Self.t0)
    }

    @Test("a claim against a live lease is refused, and says who holds it")
    func liveLeaseIsNotStolen() {
        var table = LeaseTable()
        _ = table.claim(claim(), from: Self.mac, name: "this Mac", now: Self.t0)
        let result = table.claim(claim(), from: Self.phone, name: "iPhone", now: Self.t0)
        guard case .held(let holder) = result else {
            Issue.record("a claim without takeover must be refused, got \(result)")
            return
        }
        #expect(holder.clientID == Self.mac)
        // Refused means nothing moved: the refusal must not be a partial takeover.
        #expect(table.holds(Self.mac, .audio))
        #expect(!table.holds(Self.phone, .audio))
    }

    @Test("takeover displaces the holder and says who it was")
    func takeoverDisplaces() {
        var table = LeaseTable()
        _ = table.claim(claim(), from: Self.mac, name: "this Mac", now: Self.t0)
        let result = table.claim(
            claim(takeover: true), from: Self.phone, name: "iPhone",
            now: Self.t0.addingTimeInterval(5))
        guard case .granted(let grant, let displaced) = result else {
            Issue.record("a takeover must be granted, got \(result)")
            return
        }
        #expect(grant.holder == Self.phone)
        #expect(displaced?.clientID == Self.mac, "the server has to tell the former holder")
        #expect(table.holds(Self.phone, .audio))
        #expect(!table.holds(Self.mac, .audio))
        #expect(table.holder(of: .audio)?.since == Self.t0.addingTimeInterval(5))
    }

    @Test("re-claiming your own live lease is not a takeover, and keeps `since`")
    func reclaimIsNotTakeover() {
        var table = LeaseTable()
        _ = table.claim(claim(), from: Self.mac, name: "this Mac", now: Self.t0)
        let result = table.claim(
            claim(), from: Self.mac, name: "this Mac", now: Self.t0.addingTimeInterval(3))
        guard case .granted(let grant, let displaced) = result else {
            Issue.record("a re-claim by the holder must be granted, got \(result)")
            return
        }
        #expect(displaced == nil, "nobody was displaced — it is the same device")
        #expect(grant.expiresAt == Self.t0.addingTimeInterval(18))
        #expect(table.holder(of: .audio)?.since == Self.t0, "the holder has held it since t0")
    }

    // `renew`, `release` and the coarse `expire` tick were removed 2026-09-17
    // (owner review of PR #130, natter#TBD) as unreachable with today's single
    // in-process client, which claims once at start with a TTL longer than any
    // session; their rows (`renewExtends`, `renewAfterExpiryIsRefused`,
    // `releaseFrees`, `expiryFrees`) went with them.

    @Test("an expired lease is claimable by anyone, with no takeover flag")
    func expiredLeaseIsFree() {
        var table = LeaseTable()
        _ = table.claim(claim(), from: Self.mac, name: "this Mac", now: Self.t0)
        let result = table.claim(
            claim(), from: Self.phone, name: "iPhone", now: Self.t0.addingTimeInterval(20))
        #expect(grant(result)?.holder == Self.phone)
    }
}
