import Foundation

extension VaultPayload {
    /// How long a record stays in Recently Deleted before it becomes a tombstone.
    public static let trashRetention: TimeInterval = 30 * 24 * 3600
    public static let trashRetentionDays = Int(trashRetention / 86400)

    public var activeRecords: [Record] { records.filter(\.isActive) }
    public var trashedRecords: [Record] { records.filter(\.isTrashed) }

    public func record(_ id: UUID) -> Record? { records.first { $0.id == id } }

    /// Inserts or replaces a record, stamping `modifiedAt`.
    public mutating func upsert(_ record: Record, now: Date = .nowMilliseconds()) {
        var record = record
        record.modifiedAt = now
        if let i = records.firstIndex(where: { $0.id == record.id }) {
            records[i] = record
        } else {
            records.append(record)
        }
    }

    public mutating func trash(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].isActive else { return }
        records[i].trashedAt = now
        records[i].modifiedAt = now
    }

    public mutating func restore(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].isTrashed else { return }
        records[i].trashedAt = nil
        records[i].modifiedAt = now
    }

    /// Permanently deletes: the record becomes a tombstone (kept for sync).
    public mutating func purge(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), !records[i].isTombstone else { return }
        records[i].makeTombstone(at: now)
    }

    /// Converts records trashed longer than `trashRetention` into tombstones dated exactly
    /// `trashedAt + trashRetention` (an "expiry tombstone"; see `incomingWins`).
    /// Returns true if anything changed.
    @discardableResult
    public mutating func purgeExpiredTrash(now: Date = .nowMilliseconds()) -> Bool {
        var changed = false
        for i in records.indices {
            if let trashed = records[i].trashedAt, !records[i].isTombstone,
               now.timeIntervalSince(trashed) >= Self.trashRetention {
                records[i].makeTombstone(at: Self.expiryDate(trashedAt: trashed))
                changed = true
            }
        }
        return changed
    }

    static func expiryDate(trashedAt: Date) -> Date {
        Date(unixMilliseconds: trashedAt.unixMilliseconds + Int64(trashRetention * 1000))
    }

    /// Merges records from another payload, record by record (DESIGN.md §10). Settings stay
    /// local. Returns the number of records added or updated.
    @discardableResult
    public mutating func merge(_ other: VaultPayload) -> Int {
        var changed = 0
        var index = Dictionary(records.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for incoming in other.records {
            guard let i = index[incoming.id] else {
                index[incoming.id] = records.count
                records.append(incoming)
                changed += 1
                continue
            }
            if Self.incomingWins(local: records[i], incoming: incoming) {
                records[i] = incoming
                changed += 1
            }
        }
        return changed
    }

    /// The merge rule. It is symmetric, so every device picks the same winner:
    /// - a tombstone beats a live record changed at or before its deletion, except that an
    ///   *expiry* tombstone loses to a record that was restored or edited after it was trashed
    ///   (on another device, while this one still had it in Recently Deleted);
    /// - otherwise the newer `modifiedAt` wins;
    /// - equal timestamps with different content: the greater JSON encoding wins.
    static func incomingWins(local: Record, incoming: Record) -> Bool {
        if local == incoming { return false }
        switch (local.isTombstone, incoming.isTombstone) {
        case (true, false): return !tombstone(local, beats: incoming)
        case (false, true): return tombstone(incoming, beats: local)
        default: break
        }
        if incoming.modifiedAt != local.modifiedAt {
            return incoming.modifiedAt > local.modifiedAt
        }
        let a = (try? VaultFile.jsonEncoder.encode(incoming)) ?? Data()
        let b = (try? VaultFile.jsonEncoder.encode(local)) ?? Data()
        return b.lexicographicallyPrecedes(a)
    }

    private static func tombstone(_ tombstone: Record, beats live: Record) -> Bool {
        guard let deletedAt = tombstone.deletedAt else { return false }
        if tombstone.isExpiryTombstone, let trashedAt = tombstone.trashedAt,
           live.trashedAt == nil, live.modifiedAt > trashedAt {
            return false
        }
        return deletedAt >= live.modifiedAt
    }
}

extension Record {
    /// A tombstone created by trash expiry rather than by an explicit permanent delete.
    var isExpiryTombstone: Bool {
        guard let deletedAt, let trashedAt else { return false }
        return deletedAt == VaultPayload.expiryDate(trashedAt: trashedAt)
    }
}
