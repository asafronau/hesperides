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
        // A backup is stamped with the time of the save that created it, so backups exist for days 1–4:
        // the 10 latest (all on day 4) plus the newest of days 1–3.
        #expect(backups.count <= VaultRepository.keepLatest + VaultRepository.keepDailyForDays)
        #expect(backups.count > VaultRepository.keepLatest)
        let days = Set(backups.map { Calendar.current.startOfDay(for: $0.date) })
        #expect(days.count == 4)
        #expect(backups.count == VaultRepository.keepLatest + 3)
    }

    @Test func rewrapBackupsAfterPasswordChange() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        var vault = try makeVault(password: "old")
        let t0 = Date(unixMilliseconds: 1_800_000_000_000)
        try repo.write(try vault.sealed(), now: t0)
        vault.payload.upsert(sampleLogin())
        try repo.write(try vault.sealed(), now: t0.addingTimeInterval(1))

        // A backup belonging to a different vault must be left untouched.
        let foreign = try makeVault(password: "other").sealed()
        let foreignURL = repo.backupsDirectory.appending(path: "vault-1.hesp.bak")
        try foreign.write(to: foreignURL)

        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())
        try repo.write(try vault.sealed(), now: t0.addingTimeInterval(2))
        try repo.rewrapBackups(using: vault)

        for backup in repo.listBackups() where backup.url.lastPathComponent != foreignURL.lastPathComponent {
            let data = try repo.readBackup(backup)
            #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: data, password: "old") }
            _ = try UnlockedVault.open(file: data, password: "new")
        }
        #expect(try Data(contentsOf: foreignURL) == foreign)
    }

    @Test func replaceRefusesNonVaults() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        #expect(throws: VaultError.notAVault) { try repo.replaceVault(with: Data("not a vault".utf8)) }
    }
}
