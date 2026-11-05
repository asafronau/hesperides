import Foundation

extension VaultPayload {
    /// How long a record stays in Recently Deleted before it becomes a tombstone.
    public static let trashRetention: TimeInterval = 30 * 24 * 3600
    public static let trashRetentionDays = Int(trashRetention / 86400)

    public var activeRecords: [Record] { records.filter(\.isActive) }
    public var trashedRecords: [Record] { records.filter(\.isTrashed) }

    public func record(_ id: UUID) -> Record? { records.first { $0.id == id } }

    /// The `modifiedAt` for a local change to a record last modified at `previous`: now, but
    /// always later than `previous`. A version stamped in the future (by a device whose clock
    /// was ahead) would otherwise beat every later edit made here (VAULT_FORMAT.md §7).
    static func stamp(after previous: Date?, now: Date) -> Date {
        guard let previous, previous >= now else { return now }
        let next = min(previous.unixMilliseconds + 1, Date.maximumTimestamp)
        return Date(unixMilliseconds: next)
    }

    /// Inserts or replaces a record, stamping `modifiedAt`, and `passwordChangedAt` if a
    /// password field of an existing record changed. A new record is also stamped
    /// `createdAt`: it is created when first saved, not when its editor opened.
    public mutating func upsert(_ record: Record, now: Date = .nowMilliseconds()) {
        var record = record
        if let i = records.firstIndex(where: { $0.id == record.id }) {
            record.modifiedAt = Self.stamp(after: records[i].modifiedAt, now: now)
            if records[i].passwordValues != record.passwordValues { record.passwordChangedAt = record.modifiedAt }
            records[i] = record
        } else {
            record.createdAt = now
            record.modifiedAt = now
            records.append(record)
        }
    }

    public mutating func trash(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].isActive else { return }
        records[i].trashedAt = now
        records[i].modifiedAt = Self.stamp(after: records[i].modifiedAt, now: now)
    }

    public mutating func restore(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].isTrashed else { return }
        records[i].trashedAt = nil
        records[i].modifiedAt = Self.stamp(after: records[i].modifiedAt, now: now)
    }

    /// Permanently deletes: the record becomes a tombstone (kept for sync).
    public mutating func purge(_ id: UUID, now: Date = .nowMilliseconds()) {
        guard let i = records.firstIndex(where: { $0.id == id }), !records[i].isTombstone else { return }
        records[i].makeTombstone(at: Self.stamp(after: records[i].modifiedAt, now: now))
    }

    /// Converts records trashed longer than `trashRetention` into tombstones. An expiry
    /// tombstone keeps the record's `modifiedAt` (the moment it was trashed), so a copy that
    /// was restored or edited later on another device still wins the merge; `deletedAt` is
    /// set to `trashedAt + trashRetention`. Returns true if anything changed.
    @discardableResult
    public mutating func purgeExpiredTrash(now: Date = .nowMilliseconds()) -> Bool {
        var changed = false
        for i in records.indices {
            if let trashed = records[i].trashedAt, !records[i].isTombstone,
               now.timeIntervalSince(trashed) >= Self.trashRetention {
                let modified = records[i].modifiedAt
                records[i].makeTombstone(at: Self.expiryDate(trashedAt: trashed))
                records[i].modifiedAt = modified
                changed = true
            }
        }
        return changed
    }

    static func expiryDate(trashedAt: Date) -> Date {
        let (ms, overflow) = trashedAt.unixMilliseconds.addingReportingOverflow(Int64(trashRetention * 1000))
        return Date(unixMilliseconds: overflow ? Date.maximumTimestamp : min(ms, Date.maximumTimestamp))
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

    /// The merge rule (DESIGN.md §10). It is a total order on versions of a record, so every
    /// device picks the same winner and the result does not depend on the order of syncs:
    /// 1. the newer `modifiedAt` wins;
    /// 2. on equal timestamps a tombstone beats a live record;
    /// 3. otherwise the greater canonical JSON encoding wins.
    /// Explicit deletes set `modifiedAt` to the time of deletion. Expiry tombstones keep the
    /// time the record was trashed, so they lose to a restore or edit made after that.
    static func incomingWins(local: Record, incoming: Record) -> Bool {
        if local == incoming { return false }
        if incoming.modifiedAt != local.modifiedAt {
            return incoming.modifiedAt > local.modifiedAt
        }
        if incoming.isTombstone != local.isTombstone {
            return incoming.isTombstone
        }
        let a = (try? VaultFile.jsonEncoder.encode(incoming)) ?? Data()
        let b = (try? VaultFile.jsonEncoder.encode(local)) ?? Data()
        return b.lexicographicallyPrecedes(a)
    }
}

extension Record {
    /// A tombstone created by trash expiry rather than by an explicit permanent delete.
    var isExpiryTombstone: Bool {
        guard let deletedAt, let trashedAt else { return false }
        return deletedAt == VaultPayload.expiryDate(trashedAt: trashedAt)
    }
}
