import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct SettingsAndPasswordTests {
    @Test func settingsAreSaved() async throws {
        let device = try await TestDevice.withVault()
        device.model.updateSettings { $0.autoLockSeconds = 600 }
        #expect(device.model.settings.autoLockSeconds == 600)
        #expect(try device.vaultOnDisk().payload.settings.autoLockSeconds == 600)
    }

    @Test func unchangedSettingsAreNotWritten() async throws {
        let device = try await TestDevice.withVault()
        let file = try device.model.repository.readVault()
        device.model.updateSettings { $0.autoLockSeconds = $0.autoLockSeconds }
        #expect(try device.model.repository.readVault() == file)
    }

    @Test func changingThePasswordReplacesTheOldOne() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("Bank"))

        try await device.model.changePassword(current: defaultPassword, new: "new password")

        #expect(throws: VaultError.wrongPasswordOrCorrupted) { try device.vaultOnDisk() }
        #expect(try device.vaultOnDisk(password: "new password").payload.activeRecords.map(\.title) == ["Bank"])
        #expect(device.model.phase == .unlocked)
        // Backups were re-encrypted too: none opens with the old password any more.
        for backup in device.model.repository.listBackups() {
            let file = try device.model.repository.readBackup(backup)
            #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: file, password: defaultPassword) }
        }
    }

    @Test func aWrongCurrentPasswordChangesNothing() async throws {
        let device = try await TestDevice.withVault()
        await #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try await device.model.changePassword(current: "wrong", new: "new password")
        }
        #expect(try device.vaultOnDisk().vaultID == device.model.vault?.vaultID)
    }

    @Test func lockingDuringAPasswordChangeAbortsIt() async throws {
        let device = try await TestDevice.withVault()
        let change = Task { try await device.model.changePassword(current: defaultPassword, new: "new password") }
        await Task.yield()  // let it start Argon2
        device.model.lock()

        await #expect(throws: (any Error).self) { try await change.value }
        #expect(try device.vaultOnDisk(password: defaultPassword).vaultID != nil)
    }

    @Test func changingThePasswordStopsSync() async throws {
        let device = try await TestDevice.withVault()
        device.model.sync.startSync()
        try await device.model.changePassword(current: defaultPassword, new: "new password")
        #expect(device.model.sync.status == .idle)
        #expect(device.model.sync.peers.isEmpty)
    }

    @Test func aStaleCopyOfTheAppCannotUndoAPasswordChange() async throws {
        // Two copies of the app on the same vault, e.g. a second instance on the Mac.
        let device = try await TestDevice.withVault()
        let stale = AppModel(dependencies: .init(
            repository: device.model.repository, pasteboard: FakePasteboard(), network: LoopbackNetwork(),
            device: DeviceIdentity(kind: "Mac", name: "Second copy"), makeKDF: { fastKDF() }))
        try await stale.unlock(password: defaultPassword)

        try await device.model.changePassword(current: defaultPassword, new: "new password")
        stale.toggleFavorite(UUID())  // no-op: nothing written
        stale.newRecord(template: Templates.note)
        var draft = try #require(stale.presentation.editing).record
        draft.title = "Written by the stale copy"

        #expect(throws: VaultError.changedOnDisk) {
            try stale.save(draft, in: #require(stale.presentation.editing))
        }
        #expect(try device.vaultOnDisk(password: "new password").payload.records.isEmpty)
    }
}
