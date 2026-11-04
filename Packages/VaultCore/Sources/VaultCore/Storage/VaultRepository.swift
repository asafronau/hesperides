import Foundation

/// On-disk storage: the vault file plus encrypted backups (DESIGN.md §6).
/// Everything stored here is ciphertext.
public struct VaultRepository: Sendable {
    public struct Backup: Identifiable, Hashable, Sendable {
        public let url: URL
        public let date: Date
        /// A copy of a vault that was *replaced* (by a restore, pairing or file import). Kept
        /// out of normal pruning so it survives as a safety net.
        public let isKept: Bool
        public var id: URL { url }
    }

    /// Rolling backups: the newest `keepLatest`, plus the newest of each of the last
    /// `keepDailyForDays` days. Kept backups (replaced vaults): the newest `keepReplaced`.
    public static let keepLatest = 10
    public static let keepDailyForDays = 7
    public static let keepReplaced = 5

    public let directory: URL
    public var vaultURL: URL { directory.appending(path: "vault.hesp") }
    public var backupsDirectory: URL { directory.appending(path: "Backups", directoryHint: .isDirectory) }

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/Hesperides` (inside the app container when sandboxed).
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Hesperides", directoryHint: .isDirectory)
    }

    public var vaultExists: Bool { FileManager.default.fileExists(atPath: vaultURL.path) }

    public func readVault() throws(VaultError) -> Data {
        do { return try Data(contentsOf: vaultURL) } catch { throw .io("Could not read the vault: \(error.localizedDescription)") }
    }

    /// Atomically replaces the vault with `data`, keeping the current file as a backup.
    public func write(_ data: Data, now: Date = Date()) throws(VaultError) {
        try write(data, backup: .rolling, now: now)
    }

    /// Replaces the vault with another file (restore, pairing, import). The current file is
    /// kept as a "replaced vault" backup.
    public func replaceVault(with data: Data, now: Date = Date()) throws(VaultError) {
        _ = try VaultFile.parse(data)  // refuse anything that is not a vault
        try write(data, backup: .kept, now: now)
    }

    enum BackupPolicy { case none, rolling, kept }

    func write(_ data: Data, backup: BackupPolicy, now: Date = Date()) throws(VaultError) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if backup != .none, vaultExists {
                try backUpCurrentFile(kept: backup == .kept, now: now)
            }
            try Self.atomicWrite(data, to: vaultURL)
        } catch {
            throw .io("Could not save the vault: \(error.localizedDescription)")
        }
        pruneBackups(now: now)  // best effort: the save itself has succeeded
    }

    // MARK: Password change

    /// Persists a master password change (VAULT_FORMAT.md §6): every backup of this vault is
    /// re-encrypted for `updated`'s key, and the vault is replaced without keeping the old
    /// file. Either everything ends up on the new key, or (on error) nothing changed.
    ///
    /// 1. Re-encrypted backups are staged next to the originals (`.pending`).
    /// 2. The vault is written. If that fails, the staged files are removed.
    /// 3. The staged files replace the originals. If the app dies before this finishes,
    ///    `finishPendingReencryption(using:)` completes it on the next unlock.
    ///
    /// Backups that open with neither key are damaged and are deleted, except replaced-vault
    /// backups, which may belong to an older key on purpose and are left alone.
    public func commitPasswordChange(from previous: UnlockedVault, to updated: UnlockedVault) throws(VaultError) {
        var staged: [(original: URL, pending: URL)] = []
        var damaged: [URL] = []
        func discardStaged() { for item in staged { try? FileManager.default.removeItem(at: item.pending) } }

        for backup in listBackups() {
            guard let data = try? readBackup(backup),
                  let header = try? VaultHeader(file: data), header.vaultID == updated.vaultID
            else { continue }
            guard let reencrypted = try? updated.reencrypt(file: data, previous: previous) else {
                if !backup.isKept { damaged.append(backup.url) }
                continue
            }
            let pending = Self.pendingURL(for: backup.url)
            do {
                try Self.atomicWrite(reencrypted, to: pending)
            } catch {
                discardStaged()
                throw .io("Could not re-encrypt the backups: \(error.localizedDescription). Nothing was changed.")
            }
            staged.append((backup.url, pending))
        }

        do {
            try write(updated.sealed(), backup: .none)
        } catch {
            discardStaged()
            throw error
        }

        for item in staged { try? Self.replace(item.original, with: item.pending) }
        for url in damaged { try? FileManager.default.removeItem(at: url) }
    }

    /// Completes an interrupted `commitPasswordChange`: staged backups that open with the
    /// current key replace their originals; others (the change never happened) are removed.
    public func finishPendingReencryption(using vault: UnlockedVault) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        for pending in urls where pending.pathExtension == Self.pendingExtension {
            let original = pending.deletingPathExtension()
            if let data = try? Data(contentsOf: pending), (try? vault.openSibling(file: data)) != nil {
                try? Self.replace(original, with: pending)
            } else {
                try? FileManager.default.removeItem(at: pending)
            }
        }
    }

    // MARK: Backups

    private static let backupPrefix = "vault-"
    private static let rollingSuffix = ".hesp.bak"
    private static let keptSuffix = ".kept.hesp.bak"
    private static let pendingExtension = "pending"

    private func backupURL(milliseconds: Int64, kept: Bool) -> URL {
        backupsDirectory.appending(path: "\(Self.backupPrefix)\(milliseconds)\(kept ? Self.keptSuffix : Self.rollingSuffix)")
    }

    private static func parseBackup(_ url: URL) -> Backup? {
        let name = url.lastPathComponent
        let kept = name.hasSuffix(keptSuffix)
        let suffix = kept ? keptSuffix : rollingSuffix
        guard name.hasPrefix(backupPrefix), name.hasSuffix(suffix),
              let ms = Int64(name.dropFirst(backupPrefix.count).dropLast(suffix.count))
        else { return nil }
        return Backup(url: url, date: Date(unixMilliseconds: ms), isKept: kept)
    }

    private static func pendingURL(for url: URL) -> URL { url.appendingPathExtension(pendingExtension) }

    /// Newest first.
    public func listBackups() -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap(Self.parseBackup).sorted { $0.date > $1.date }
    }

    public func readBackup(_ backup: Backup) throws(VaultError) -> Data {
        do { return try Data(contentsOf: backup.url) } catch { throw .io("Could not read the backup: \(error.localizedDescription)") }
    }

    private func backUpCurrentFile(kept: Bool, now: Date) throws {
        try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        var ms = now.unixMilliseconds
        while FileManager.default.fileExists(atPath: backupURL(milliseconds: ms, kept: kept).path) { ms += 1 }
        // Read + atomic write (not copyItem) so the backup gets the same file protection.
        try Self.atomicWrite(Data(contentsOf: vaultURL), to: backupURL(milliseconds: ms, kept: kept))
    }

    /// Applies the retention rules. Best effort: a file that can't be removed stays.
    func pruneBackups(now: Date, calendar: Calendar = .current) {
        let backups = listBackups()
        let rolling = backups.filter { !$0.isKept }
        var keep = Set(rolling.prefix(Self.keepLatest).map(\.url))
        keep.formUnion(backups.filter(\.isKept).prefix(Self.keepReplaced).map(\.url))
        let cutoff = calendar.date(byAdding: .day, value: -Self.keepDailyForDays, to: now) ?? now
        var seenDays = Set<DateComponents>()
        for backup in rolling where backup.date >= cutoff {
            let day = calendar.dateComponents([.year, .month, .day], from: backup.date)
            if seenDays.insert(day).inserted { keep.insert(backup.url) }
        }
        for backup in backups where !keep.contains(backup.url) {
            try? FileManager.default.removeItem(at: backup.url)
        }
    }

    static func atomicWrite(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    /// Atomically replaces `original` with `replacement` (a file in the same directory).
    private static func replace(_ original: URL, with replacement: URL) throws {
        _ = try FileManager.default.replaceItemAt(original, withItemAt: replacement)
    }
}
