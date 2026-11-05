import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct VaultLifecycleTests {
    @Test func startsInSetupWithoutAVaultAndLockedWithOne() async throws {
        let device = TestDevice()
        #expect(device.model.phase == .needsSetup)

        try await device.model.createVault(password: defaultPassword)
        let relaunched = AppModel(dependencies: .init(
            repository: device.model.repository, pasteboard: FakePasteboard(), network: LoopbackNetwork(),
            device: DeviceIdentity(kind: "Mac", name: "Relaunched")))
        #expect(relaunched.phase == .locked)
        #expect(relaunched.vault == nil)
    }

    @Test func createVaultSavesAnEmptyVaultAndUnlocks() async throws {
        let device = try await TestDevice.withVault()
        #expect(device.model.phase == .unlocked)
        #expect(device.model.payload?.records.isEmpty == true)
        #expect(try device.vaultOnDisk().vaultID == device.model.vault?.vaultID)
    }

    @Test func unlockNeedsTheRightPassword() async throws {
        let device = try await TestDevice.withVault()
        device.model.lock()

        await #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try await device.model.unlock(password: "wrong")
        }
        #expect(device.model.phase == .locked)

        try await device.model.unlock(password: defaultPassword)
        #expect(device.model.phase == .unlocked)
    }

    @Test func lockForgetsTheVaultAndEverythingOnScreen() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        device.model.edit(record)
        device.model.presentation.showGenerator = true
        device.model.presentation.syncSheet = .sync
        device.model.showToast("hello")

        device.model.lock()

        #expect(device.model.phase == .locked)
        #expect(device.model.vault == nil)
        #expect(device.model.payload == nil)
        #expect(device.model.presentation.editing == nil)
        #expect(device.model.presentation.showGenerator == false)
        #expect(device.model.presentation.syncSheet == nil)
        #expect(device.model.presentation.toast == nil)
    }

    @Test func lockingTwiceOrWithoutAVaultDoesNothing() async throws {
        let fresh = TestDevice()
        fresh.model.lock()
        #expect(fresh.model.phase == .needsSetup)

        let device = try await TestDevice.withVault()
        device.model.lock()
        device.model.lock()
        #expect(device.model.phase == .locked)
    }

    @Test func dataSurvivesLockAndUnlock() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("Bank"))
        device.model.lock()
        try await device.model.unlock(password: defaultPassword)
        #expect(device.activeTitles == ["Bank"])
    }

    @Test func expiredTrashIsPurgedOnUnlock() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Old"))
        // Trashed 31 days ago, written directly to disk as an older app run would have.
        var vault = try device.vaultOnDisk()
        try vault.update { $0.trash(record.id, now: Date().addingTimeInterval(-31 * 86400)) }
        try device.model.repository.write(vault.sealed())
        device.model.lock()

        try await device.model.unlock(password: defaultPassword)

        #expect(device.model.payload?.record(record.id)?.isTombstone == true)
        #expect(try device.vaultOnDisk().payload.record(record.id)?.isTombstone == true)
    }

    @Test func replacingTheVaultKeepsTheOldOneAsABackupAndLocks() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("Mine"))
        let other = try await TestDevice.withVault(password: "other password")
        try other.add(login("Theirs"))

        try device.model.replaceVault(with: other.model.sealedVault())

        #expect(device.model.phase == .locked)
        try await device.model.unlock(password: "other password")
        #expect(device.activeTitles == ["Theirs"])
        let kept = device.model.repository.listBackups().filter(\.isKept)
        #expect(kept.count == 1)
    }

    @Test func replacingFromSetupEndsLocked() async throws {
        let source = try await TestDevice.withVault()
        let device = TestDevice()
        try device.model.replaceVault(with: source.model.sealedVault())
        #expect(device.model.phase == .locked)
        try await device.model.unlock(password: defaultPassword)
        #expect(device.model.vault?.vaultID == source.model.vault?.vaultID)
    }

    @Test func replacingWithSomethingThatIsNotAVaultChangesNothing() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("Mine"))
        #expect(throws: VaultError.notAVault) {
            try device.model.replaceVault(with: Data("not a vault".utf8))
        }
        // Still unlocked, with the same vault: a bad file doesn't lock the user out.
        #expect(device.model.phase == .unlocked)
        #expect(device.activeTitles == ["Mine"])
        #expect(device.model.repository.listBackups().filter(\.isKept).isEmpty)
    }

    @Test func restoringABackupBringsBackItsContents() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("First"))
        let backupWithFirst = try #require(device.model.repository.listBackups().first)
        try device.add(login("Second"))

        try device.model.restore(backupWithFirst)

        try await device.model.unlock(password: defaultPassword)
        #expect(!device.activeTitles.contains("Second"))
    }

    @Test func lockedModelRefusesToExport() async throws {
        let device = try await TestDevice.withVault()
        device.model.lock()
        #expect(throws: AppError.locked) { try device.model.sealedVault() }
    }
}
