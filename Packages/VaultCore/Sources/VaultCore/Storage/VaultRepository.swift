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

    /// Backs up the current file, then atomically replaces it with `data`.
    public func write(_ data: Data, now: Date = Date()) throws(VaultError) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if vaultExists {
                try backupCurrent(now: now)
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

    public func listBackups() -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url -> Backup? in
            let name = url.lastPathComponent
            guard name.hasPrefix("vault-"), name.hasSuffix(".hesp.bak"),
                  let ms = Int64(name.dropFirst("vault-".count).dropLast(".hesp.bak".count))
            else { return nil }
            return Backup(url: url, date: Date(unixMilliseconds: ms))
        }
        .sorted { $0.date > $1.date }
    }

    public func readBackup(_ backup: Backup) throws(VaultError) -> Data {
        do { return try Data(contentsOf: backup.url) } catch { throw .io("Could not read the backup: \(error.localizedDescription)") }
    }

    /// Re-encrypts every backup of this vault under the vault's current header, so old
    /// master passwords stop working on them (DESIGN.md §4). Backups of other vaults are left alone.
    public func rewrapBackups(using vault: UnlockedVault) throws(VaultError) {
        for backup in listBackups() {
            let data = try readBackup(backup)
            guard let header = try? UnlockedVault.peekHeader(file: data), header.vaultId == vault.vaultID else { continue }
            let rewrapped = try vault.rewrap(file: data)
            do { try Self.atomicWrite(rewrapped, to: backup.url) } catch {
                throw .io("Could not update a backup: \(error.localizedDescription)")
            }
        }
    }

    private func backupCurrent(now: Date) throws {
        try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        var ms = now.unixMilliseconds
        var target = backupsDirectory.appending(path: "vault-\(ms).hesp.bak")
        while FileManager.default.fileExists(atPath: target.path) {
            ms += 1
            target = backupsDirectory.appending(path: "vault-\(ms).hesp.bak")
        }
        try FileManager.default.copyItem(at: vaultURL, to: target)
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
