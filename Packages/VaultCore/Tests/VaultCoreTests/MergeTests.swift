import Foundation
import Testing
@testable import VaultCore

/// The per-record merge rule (DESIGN.md §10) and sibling merges between devices.
@Suite struct MergeTests {
    let t0 = Date(unixMilliseconds: 1_000_000_000_000)

    /// Merges in both directions from the same starting states; both results must agree.
    func mergedBothWays(_ a: VaultPayload, _ b: VaultPayload) -> (VaultPayload, VaultPayload) {
        var ab = a; ab.merge(b)
        var ba = b; ba.merge(a)
        return (ab, ba)
    }

    func payload(_ records: Record...) -> VaultPayload {
        var p = VaultPayload(vaultID: UUID(uuidString: "8C1D3E3A-4B6F-4A52-9C7E-2F0B9D51A6C4")!, now: t0)
        p.records = records
        return p
    }

    func edited(_ r: Record, title: String, at seconds: Double) -> Record {
        var r = r
        r.title = title
        r.modifiedAt = t0.addingTimeInterval(seconds)
        return r
    }

    @Test func newerEditWins() {
        let base = Record(template: Templates.login, title: "Old", now: t0)
        let local = payload(base)
        let remote = payload(edited(base, title: "New", at: 10))
        let (ab, ba) = mergedBothWays(local, remote)
        #expect(ab.record(base.id)?.title == "New")
        #expect(ab.records == ba.records)

        var unchanged = remote
        #expect(unchanged.merge(local) == 0)
    }

    @Test func sameTimestampConflictIsCommutative() {
        let base = Record(template: Templates.login, title: "Base", now: t0)
        let a = payload(edited(base, title: "Edited on A", at: 5))
        let b = payload(edited(base, title: "Edited on B", at: 5))
        let (ab, ba) = mergedBothWays(a, b)
        #expect(ab.records == ba.records)
    }

    @Test func tombstoneBeatsEarlierEditBothWays() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var deleted = payload(base); deleted.purge(base.id, now: t0.addingTimeInterval(20))
        let edited = payload(edited(base, title: "Edited before delete", at: 10))
        let (ab, ba) = mergedBothWays(deleted, edited)
        #expect(ab.record(base.id)?.isTombstone == true)
        #expect(ab.records == ba.records)
    }

    @Test func tombstoneWinsTiesWithEdits() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var deleted = payload(base); deleted.purge(base.id, now: t0.addingTimeInterval(10))
        let edited = payload(edited(base, title: "Same instant", at: 10))
        let (ab, ba) = mergedBothWays(deleted, edited)
        #expect(ab.record(base.id)?.isTombstone == true)
        #expect(ab.records == ba.records)
    }

    @Test func editAfterDeleteResurrects() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var deleted = payload(base); deleted.purge(base.id, now: t0.addingTimeInterval(10))
        let edited = payload(edited(base, title: "Edited after delete", at: 20))
        let (ab, ba) = mergedBothWays(deleted, edited)
        #expect(ab.record(base.id)?.title == "Edited after delete")
        #expect(ab.records == ba.records)
    }

    @Test func twoTombstonesConverge() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var a = payload(base); a.purge(base.id, now: t0.addingTimeInterval(10))
        var b = payload(base); b.purge(base.id, now: t0.addingTimeInterval(20))
        let (ab, ba) = mergedBothWays(a, b)
        #expect(ab.records == ba.records)
        #expect(ab.record(base.id)?.isTombstone == true)
    }

    /// Device A is offline with the record in Recently Deleted for over 30 days; meanwhile
    /// the user restores it on B. A's expiry must not wipe the restored record.
    @Test func restoreElsewhereBeatsTrashExpiry() {
        let base = Record(template: Templates.login, title: "Keep me", now: t0)
        var start = payload(base)
        start.trash(base.id, now: t0.addingTimeInterval(1))

        var a = start
        a.purgeExpiredTrash(now: t0.addingTimeInterval(1 + VaultPayload.trashRetention + 86400))
        #expect(a.record(base.id)?.isTombstone == true)

        var b = start
        b.restore(base.id, now: t0.addingTimeInterval(3600))

        let (ab, ba) = mergedBothWays(a, b)
        #expect(ab.record(base.id)?.title == "Keep me")
        #expect(ab.record(base.id)?.isActive == true)
        #expect(ab.records == ba.records)
    }

    @Test func explicitPurgeStillBeatsEarlierRestore() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var start = payload(base)
        start.trash(base.id, now: t0.addingTimeInterval(1))
        var a = start; a.purge(base.id, now: t0.addingTimeInterval(100))
        var b = start; b.restore(base.id, now: t0.addingTimeInterval(50))
        let (ab, ba) = mergedBothWays(a, b)
        #expect(ab.record(base.id)?.isTombstone == true)
        #expect(ab.records == ba.records)
    }

    /// Three devices, merged in different orders, must end up identical (the rule is a total
    /// order). A: expiry tombstone. B: restored after trashing. C: trashed and purged later.
    @Test func threeDevicesConvergeInAnyOrder() {
        let base = Record(template: Templates.login, title: "x", now: t0)
        var start = payload(base)
        start.trash(base.id, now: t0.addingTimeInterval(1))
        var a = start; a.purgeExpiredTrash(now: t0.addingTimeInterval(1 + VaultPayload.trashRetention))
        var b = start; b.restore(base.id, now: t0.addingTimeInterval(100))
        var c = start; c.purge(base.id, now: t0.addingTimeInterval(200))

        func merged(_ order: [VaultPayload]) -> Record? {
            var result = order[0]
            for p in order.dropFirst() { result.merge(p) }
            return result.record(base.id)
        }
        let orders = [[a, b, c], [a, c, b], [b, a, c], [b, c, a], [c, a, b], [c, b, a]]
        let results = orders.map(merged)
        #expect(Set(results.map { $0?.deletedAt }).count == 1)
        #expect(results.allSatisfy { $0 == results[0] })
        #expect(results[0]?.isTombstone == true)  // C's purge is the latest action
    }

    @Test func newRecordsAreAdded() {
        var local = payload()
        let remote = payload(Record(template: Templates.note, title: "A", now: t0), Record(template: Templates.note, title: "B", now: t0))
        #expect(local.merge(remote) == 2)
        #expect(local.activeRecords.count == 2)
    }

    // MARK: Siblings (two devices with the same vault)

    func twoDevices() throws -> (UnlockedVault, UnlockedVault) {
        let a = try makeVault(password: "pw")
        let b = try UnlockedVault.open(file: try a.sealed(), password: "pw")
        return (a, b)
    }

    @Test func devicesConverge() throws {
        var (a, b) = try twoDevices()
        a.payload.upsert(sampleLogin(title: "From A"))
        b.payload.upsert(sampleLogin(title: "From B"))

        // Initiator A sends; responder B merges and replies; A merges the reply.
        #expect(try b.merge(sibling: b.openSibling(file: a.sealed())) == 1)
        #expect(try a.merge(sibling: a.openSibling(file: b.sealed())) == 1)
        #expect(Set(a.payload.records) == Set(b.payload.records))
        #expect(a.payload.activeRecords.count == 2)
    }

    @Test func siblingMergeNeverTakesTheHeader() throws {
        var (a, b) = try twoDevices()
        let headerBefore = b.header
        a.payload.upsert(sampleLogin())
        _ = try b.merge(sibling: b.openSibling(file: a.sealed()))
        #expect(b.header == headerBefore)
    }

    @Test func passwordChangeEndsSyncWithOldCopies() throws {
        var (a, b) = try twoDevices()
        try a.changePassword(current: "pw", new: "new pw", kdf: fastKDF(salt: Data(repeating: 3, count: 16)))
        #expect(a.syncKey != b.syncKey)
        #expect(throws: VaultError.payloadCorrupted) { try b.openSibling(file: a.sealed()) }
    }

    @Test func siblingOfAnotherVaultIsRejected() throws {
        let a = try makeVault()
        let other = try makeVault()
        #expect(throws: VaultError.vaultIDMismatch) { try a.openSibling(file: other.sealed()) }
    }
}
