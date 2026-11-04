import Foundation

/// On-disk storage: the vault file plus rolling encrypted backups (DESIGN.md §6).
/// Everything stored here is ciphertext.
public struct VaultRepository: Sendable {
    public struct Backup: Identifiable, Hashable, Sendable {
        public let url: URL
        public let date: Date
        public var id: URL { url }
    }

    public static let keepLatest = 10
    public static let keepDailyForDays = 7

    public let directory: URL
    public var vaultURL: URL { directory.appending(path: "vault.hesp") }
    public var backupsDirectory: URL { directory.appending(path: "Backups", directoryHint: .isDirectory) }

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/Hesperides` (inside the app container when sandboxed).
    public static func defaultDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appending(path: "Hesperides", directoryHint: .isDirectory)
    }

    public var vaultExists: Bool { FileManager.default.fileExists(atPath: vaultURL.path) }

    public func readVault() throws(VaultError) -> Data {
        do { return try Data(contentsOf: vaultURL) } catch { throw .io("Could not read the vault: \(error.localizedDescription)") }
    }

    /// Atomically replaces the vault with `data`. By default the current file is kept as a
    /// backup first; pass `backupCurrent: false` when the current file must not survive
    /// (e.g. after a master password change).
    public func write(_ data: Data, backupCurrent: Bool = true, now: Date = Date()) throws(VaultError) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if backupCurrent, vaultExists {
                try backUpCurrentFile(now: now)
            }
            try Self.atomicWrite(data, to: vaultURL)
            try pruneBackups(now: now)
        } catch let error as VaultError {
            throw error
        } catch {
            throw .io("Could not save the vault: \(error.localizedDescription)")
        }
    }

    /// Replaces the vault with another file (restore / import-replace). The current file is backed up first.
    public func replaceVault(with data: Data, now: Date = Date()) throws(VaultError) {
        _ = try VaultFile.parse(data)  // refuse anything that is not a vault
        try write(data, now: now)
    }

    // MARK: Backups

    private static let backupPrefix = "vault-"
    private static let backupSuffix = ".hesp.bak"

    private func backupURL(milliseconds: Int64) -> URL {
        backupsDirectory.appending(path: "\(Self.backupPrefix)\(milliseconds)\(Self.backupSuffix)")
    }

    private static func backupDate(fileName name: String) -> Date? {
        guard name.hasPrefix(backupPrefix), name.hasSuffix(backupSuffix),
              let ms = Int64(name.dropFirst(backupPrefix.count).dropLast(backupSuffix.count))
        else { return nil }
        return Date(unixMilliseconds: ms)
    }

    public func listBackups() -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            Self.backupDate(fileName: url.lastPathComponent).map { Backup(url: url, date: $0) }
        }
        .sorted { $0.date > $1.date }
    }

    public func readBackup(_ backup: Backup) throws(VaultError) -> Data {
        do { return try Data(contentsOf: backup.url) } catch { throw .io("Could not read the backup: \(error.localizedDescription)") }
    }

    /// Re-encrypts every backup of this vault for its current header and key, so the old
    /// master password stops working on them (DESIGN.md §4). `previous` is the vault as it
    /// was before a password change (its key opens the existing backups).
    ///
    /// Backups that open with neither key are deleted: they are damaged, or sealed with a key
    /// this device no longer has. Backups of other vaults are left alone. Never stops halfway.
    /// Returns the number of backups deleted.
    @discardableResult
    public func reencryptBackups(for vault: UnlockedVault, previous: UnlockedVault?) -> Int {
        var deleted = 0
        for backup in listBackups() {
            guard let data = try? readBackup(backup) else { continue }
            guard let header = try? VaultHeader(file: data), header.vaultID == vault.vaultID else { continue }
            if let reencrypted = try? vault.reencrypt(file: data, previous: previous),
               (try? Self.atomicWrite(reencrypted, to: backup.url)) != nil {
                continue
            }
            if (try? FileManager.default.removeItem(at: backup.url)) != nil { deleted += 1 }
        }
        return deleted
    }

    private func backUpCurrentFile(now: Date) throws {
        try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        var ms = now.unixMilliseconds
        while FileManager.default.fileExists(atPath: backupURL(milliseconds: ms).path) { ms += 1 }
        // Read + atomic write (not copyItem) so the backup gets the same file protection.
        try Self.atomicWrite(Data(contentsOf: vaultURL), to: backupURL(milliseconds: ms))
    }
    /// Keeps the newest `keepLatest` backups plus the newest backup of each of the last `keepDailyForDays` days.
    func pruneBackups(now: Date) throws {
        let backups = listBackups()
        var keep = Set(backups.prefix(Self.keepLatest).map(\.url))
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -Self.keepDailyForDays, to: now) ?? now
        var seenDays = Set<DateComponents>()
        for backup in backups where backup.date >= cutoff {
            let day = calendar.dateComponents([.year, .month, .day], from: backup.date)
            if seenDays.insert(day).inserted { keep.insert(backup.url) }
        }
        for backup in backups where !keep.contains(backup.url) {
            try FileManager.default.removeItem(at: backup.url)
        }
    }

    static func atomicWrite(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
}
