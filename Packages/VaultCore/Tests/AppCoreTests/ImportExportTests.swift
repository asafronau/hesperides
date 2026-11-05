import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct ImportExportTests {
    @Test func importMergesRecordsFromAVaultWithAnotherPassword() async throws {
        let device = try await TestDevice.withVault()
        try device.add(login("Mine"))
        let other = try await TestDevice.withVault(password: "other password")
        try other.add(login("Theirs"))
        try other.add(note("Their note"))

        let changed = try await device.model.importAndMerge(file: other.model.sealedVault(), password: "other password")

        #expect(changed == 2)
        #expect(device.activeTitles == ["Mine", "Theirs", "Their note"])
        #expect(try device.vaultOnDisk().payload.activeRecords.count == 3)
    }

    @Test func importingTheSameFileTwiceChangesNothingTheSecondTime() async throws {
        let device = try await TestDevice.withVault()
        let other = try await TestDevice.withVault(password: "other password")
        try other.add(login("Theirs"))
        let file = try other.model.sealedVault()
        _ = try await device.model.importAndMerge(file: file, password: "other password")
        let backups = device.model.repository.listBackups().count

        let changed = try await device.model.importAndMerge(file: file, password: "other password")

        #expect(changed == 0)
        #expect(device.model.repository.listBackups().count == backups)
    }

    @Test func importNeedsTheOtherVaultsPassword() async throws {
        let device = try await TestDevice.withVault()
        let other = try await TestDevice.withVault(password: "other password")
        await #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try await device.model.importAndMerge(file: other.model.sealedVault(), password: defaultPassword)
        }
    }

    @Test func lockingDuringAnImportAbortsIt() async throws {
        let device = try await TestDevice.withVault()
        let other = try await TestDevice.withVault(password: "other password")
        try other.add(login("Theirs"))
        let file = try other.model.sealedVault()
        let importing = Task { try await device.model.importAndMerge(file: file, password: "other password") }
        await Task.yield()
        device.model.lock()

        await #expect(throws: AppError.lockedDuringOperation) { _ = try await importing.value }
        try await device.model.unlock(password: defaultPassword)
        #expect(device.activeTitles.isEmpty)
    }

    @Test func aPeerCopyOfTheSameVaultMerges() async throws {
        let device = try await TestDevice.withVault()
        let peer = TestDevice()
        try peer.model.replaceVault(with: device.model.sealedVault())
        try await peer.model.unlock(password: defaultPassword)
        try peer.add(login("From peer"))

        #expect(try device.model.mergeFromPeer(file: peer.model.sealedVault()) == 1)
        #expect(device.activeTitles == ["From peer"])
        #expect(try device.model.mergeFromPeer(file: peer.model.sealedVault()) == 0)
    }

    @Test func anUnrelatedVaultIsNotAPeer() async throws {
        let device = try await TestDevice.withVault()
        let stranger = try await TestDevice.withVault()  // same password, different vault
        #expect(throws: (any Error).self) { try device.model.mergeFromPeer(file: stranger.model.sealedVault()) }
    }
}
