import Foundation

extension VaultPayload {
    /// How long a record stays in Recently Deleted before it becomes a tombstone.
    public static let trashRetention: TimeInterval = 30 * 24 * 3600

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

    /// Converts records trashed longer than `trashRetention` into tombstones. Returns true if anything changed.
    @discardableResult
    public mutating func purgeExpiredTrash(now: Date = .nowMilliseconds()) -> Bool {
        var changed = false
        for i in records.indices {
            if let trashed = records[i].trashedAt, !records[i].isTombstone,
               now.timeIntervalSince(trashed) >= Self.trashRetention {
                records[i].makeTombstone(at: now)
                changed = true
            }
        }
        return changed
    }

    /// Merges records from another payload, record by record (DESIGN.md §10):
    /// newer `modifiedAt` wins; a tombstone wins over edits made before its deletion.
    /// Settings stay local. Returns the number of records added or updated.
    @discardableResult
    public mutating func merge(_ other: VaultPayload) -> Int {
        var changed = 0
        var index = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($1.id, $0) })
        for incoming in other.records {
            guard let i = index[incoming.id] else {
                index[incoming.id] = records.count
                records.append(incoming)
                changed += 1
                continue
            }
            let local = records[i]
            if Self.incomingWins(local: local, incoming: incoming) {
                records[i] = incoming
                changed += 1
            }
        }
        return changed
    }

    static func incomingWins(local: Record, incoming: Record) -> Bool {
        if local == incoming { return false }
        if let localDeleted = local.deletedAt, incoming.deletedAt == nil {
            return incoming.modifiedAt > localDeleted
        }
        if let incomingDeleted = incoming.deletedAt, local.deletedAt == nil {
            return incomingDeleted >= local.modifiedAt
        }
        if incoming.modifiedAt != local.modifiedAt {
            return incoming.modifiedAt > local.modifiedAt
        }
        // Same timestamp, different content: pick deterministically so every device converges.
        let a = (try? VaultFile.jsonEncoder.encode(incoming)) ?? Data()
        let b = (try? VaultFile.jsonEncoder.encode(local)) ?? Data()
        return a.lexicographicallyPrecedes(b) == false && a != b
    }
}
