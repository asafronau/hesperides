import Foundation
import Testing
@testable import VaultCore

@Suite struct RepositoryTests {
    @Test func writeReadAndBackups() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        #expect(!repo.vaultExists)

        var vault = try makeVault()
        let t0 = Date(unixMilliseconds: 1_800_000_000_000)
        try repo.write(try vault.sealed(), now: t0)
        #expect(repo.vaultExists)
        #expect(repo.listBackups().isEmpty)  // nothing to back up on first write

        vault.payload.upsert(sampleLogin())
        try repo.write(try vault.sealed(), now: t0.addingTimeInterval(1))
        #expect(repo.listBackups().count == 1)

        let reopened = try UnlockedVault.open(file: try repo.readVault(), password: "test password")
        #expect(reopened.payload.activeRecords.count == 1)

        let backup = try UnlockedVault.open(file: try repo.readBackup(repo.listBackups()[0]), password: "test password")
        #expect(backup.payload.activeRecords.isEmpty)
    }

    @Test func pruningKeepsLatestTenPlusDailies() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        let vault = try makeVault()
        let data = try vault.sealed()
        let start = Date(unixMilliseconds: 1_800_000_000_000)

        // One save per day for 5 days, then 20 saves on the last day.
        for day in 0..<5 { try repo.write(data, now: start.addingTimeInterval(Double(day) * 86400)) }
        let lastDay = start.addingTimeInterval(4 * 86400)
        for i in 1...20 { try repo.write(data, now: lastDay.addingTimeInterval(Double(i) * 60)) }

        let backups = repo.listBackups()
        // A backup is stamped with the save that created it, so saves on days 1–4 produced
        // backups (day 0's save had nothing to back up). Kept: the 10 latest (all on day 4)
        // plus the newest of days 1–3.
        let days = Set(backups.map { Calendar.current.startOfDay(for: $0.date) })
        #expect(days.count == 4)
        #expect(backups.count == VaultRepository.keepLatest + 3)
    }

    @Test func reencryptBackupsAfterPasswordChange() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        var vault = try makeVault(password: "old")
        let t0 = Date(unixMilliseconds: 1_800_000_000_000)
        try repo.write(try vault.sealed(), now: t0)
        vault.payload.upsert(sampleLogin())
        try repo.write(try vault.sealed(), now: t0.addingTimeInterval(1))
        try repo.write(try vault.sealed(), now: t0.addingTimeInterval(2))

        // A damaged backup of this vault, and a backup belonging to another vault.
        let damagedURL = repo.backupsDirectory.appending(path: "vault-2.hesp.bak")
        var damaged = try vault.sealed()
        damaged[damaged.count - 1] ^= 0xFF
        try damaged.write(to: damagedURL)
        let foreign = try makeVault(password: "other").sealed()
        let foreignURL = repo.backupsDirectory.appending(path: "vault-1.hesp.bak")
        try foreign.write(to: foreignURL)

        let previous = vault
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())
        try repo.commitPasswordChange(from: previous, to: vault)

        #expect(!FileManager.default.fileExists(atPath: damagedURL.path))
        #expect(pendingFiles(repo).isEmpty)
        #expect(try Data(contentsOf: foreignURL) == foreign)
        let own = repo.listBackups().filter { $0.url.lastPathComponent != foreignURL.lastPathComponent }
        #expect(own.count == 2)
        for backup in own {
            let data = try repo.readBackup(backup)
            #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: data, password: "old") }
            _ = try UnlockedVault.open(file: data, password: "new")
        }
        #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: try repo.readVault(), password: "old") }
    }

    func pendingFiles(_ repo: VaultRepository) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: repo.backupsDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "pending" }
    }

    /// If the vault itself can't be written, nothing changes: backups keep the old password.
    @Test func failedPasswordChangeLeavesEverythingAsItWas() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.directory.path)
            try? FileManager.default.removeItem(at: repo.directory)
        }
        var vault = try makeVault(password: "old")
        try repo.write(try vault.sealed())
        vault.payload.upsert(sampleLogin())
        try repo.write(try vault.sealed())  // creates one backup

        let previous = vault
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())
        // Make the vault's directory read-only (the Backups subdirectory stays writable).
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: repo.directory.path)
        #expect(throws: VaultError.self) { try repo.commitPasswordChange(from: previous, to: vault) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.directory.path)

        #expect(pendingFiles(repo).isEmpty)
        _ = try UnlockedVault.open(file: try repo.readVault(), password: "old")
        for backup in repo.listBackups() { _ = try UnlockedVault.open(file: try repo.readBackup(backup), password: "old") }
    }

    /// Simulates a crash after the vault was written but before staged backups were moved.
    @Test func interruptedReencryptionIsFinishedOnUnlock() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        var vault = try makeVault(password: "old")
        try repo.write(try vault.sealed())
        vault.payload.upsert(sampleLogin())
        try repo.write(try vault.sealed())
        let backup = try #require(repo.listBackups().first)

        let previous = vault
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())
        let staged = backup.url.appendingPathExtension("pending")
        try vault.reencrypt(file: try repo.readBackup(backup), previous: previous).write(to: staged)
        let stray = repo.backupsDirectory.appending(path: "vault-5.hesp.bak.pending")
        try previous.sealed().write(to: stray)  // staged by a change that never completed

        repo.finishPendingReencryption(using: vault)
        #expect(pendingFiles(repo).isEmpty)
        _ = try UnlockedVault.open(file: try repo.readBackup(backup), password: "new")
    }

    @Test func replacedVaultsAreKeptOutOfPruning() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        let original = try makeVault(password: "first")
        try repo.write(try original.sealed())
        let replacement = try makeVault(password: "second")
        try repo.replaceVault(with: try replacement.sealed())
        for _ in 0..<(VaultRepository.keepLatest + 5) { try repo.write(try replacement.sealed()) }

        let kept = repo.listBackups().filter(\.isKept)
        #expect(kept.count == 1)
        _ = try UnlockedVault.open(file: try repo.readBackup(kept[0]), password: "first")
    }

    @Test func replaceRefusesNonVaults() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        #expect(throws: VaultError.notAVault) { try repo.replaceVault(with: Data("not a vault".utf8)) }
    }
}
