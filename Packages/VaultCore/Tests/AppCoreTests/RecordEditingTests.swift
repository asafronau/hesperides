import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct RecordEditingTests {
    @Test func newRecordOpensAnEmptyEditor() async throws {
        let device = try await TestDevice.withVault()
        device.model.newRecord(template: Templates.login)
        let session = try #require(device.model.presentation.editing)
        #expect(session.isNew)
        #expect(session.record.title.isEmpty)
        #expect(session.record.templateID == Templates.login.id)
    }

    @Test func savingANewRecordStoresItClosesTheEditorAndSelectsIt() async throws {
        let device = try await TestDevice.withVault()
        device.model.newRecord(template: Templates.login)
        var draft = try #require(device.model.presentation.editing).record
        draft.title = "  Bank  "
        draft.fields[Templates.FieldID.username] = "jane@example.com"

        let outcome = try device.model.save(draft, in: #require(device.model.presentation.editing))

        #expect(outcome == .saved)
        #expect(device.model.presentation.editing == nil)
        #expect(device.model.lastCreatedID == draft.id)
        let saved = try #require(device.vaultOnDisk().payload.record(draft.id))
        #expect(saved.title == "Bank")  // normalized
    }

    @Test func aTitleIsRequired() async throws {
        let device = try await TestDevice.withVault()
        let draft = Record(template: Templates.note, title: "   ")
        #expect(throws: AppError.titleRequired) {
            try device.model.save(draft, in: AppModel.EditSession(record: draft, isNew: true))
        }
        #expect(device.model.payload?.records.isEmpty == true)
    }

    @Test func savingAnUnchangedRecordWritesNothing() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        let fileBefore = try device.model.repository.readVault()
        device.model.edit(record)

        let outcome = try device.model.save(record, in: #require(device.model.presentation.editing))

        #expect(outcome == .unchanged)
        #expect(device.model.presentation.editing == nil)
        #expect(try device.model.repository.readVault() == fileBefore)
        #expect(device.model.payload?.record(record.id)?.modifiedAt == record.modifiedAt)
    }

    @Test func editsAreSavedAndStamped() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        device.model.edit(record)
        var draft = record
        draft.fields[Templates.FieldID.password] = "fake-new-P4ss"

        #expect(try device.model.save(draft, in: #require(device.model.presentation.editing)) == .saved)

        let saved = try #require(device.vaultOnDisk().payload.record(record.id))
        #expect(saved.value(Templates.FieldID.password) == "fake-new-P4ss")
        #expect(saved.modifiedAt > record.modifiedAt)
        #expect(saved.passwordChangedAt == saved.modifiedAt)
    }

    @Test func aChangeElsewhereDuringEditingIsAConflictUntilConfirmed() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        device.model.edit(record)
        let session = try #require(device.model.presentation.editing)
        device.model.toggleFavorite(record.id)  // e.g. a sync landed meanwhile
        #expect(device.model.changedSinceEditing(session))
        var draft = record
        draft.title = "My Bank"

        #expect(try device.model.save(draft, in: session) == .conflict)
        #expect(device.model.payload?.record(record.id)?.title == "Bank")
        #expect(device.model.presentation.editing != nil)

        #expect(try device.model.save(draft, in: session, overwrite: true) == .saved)
        #expect(device.model.payload?.record(record.id)?.title == "My Bank")
    }

    @Test func aFailedSaveKeepsTheEditorOpenAndTheVaultUnchanged() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        device.model.edit(record)
        let session = try #require(device.model.presentation.editing)
        var draft = record
        draft.title = "Renamed"

        try withReadOnlyDirectory(device.directory) {
            #expect(throws: (any Error).self) { try device.model.save(draft, in: session) }
        }

        #expect(device.model.presentation.editing != nil)
        #expect(device.model.payload?.record(record.id)?.title == "Bank")
        #expect(try device.vaultOnDisk().payload.record(record.id)?.title == "Bank")
    }

    @Test func favoriteTrashRestoreAndPurge() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))

        device.model.toggleFavorite(record.id)
        #expect(device.model.payload?.record(record.id)?.favorite == true)

        device.model.trash(record.id)
        #expect(device.model.payload?.trashedRecords.map(\.id) == [record.id])
        #expect(device.model.payload?.activeRecords.isEmpty == true)

        device.model.restore(record.id)
        #expect(device.model.payload?.activeRecords.map(\.id) == [record.id])

        device.model.trash(record.id)
        device.model.purge(record.id)
        let purged = try #require(device.vaultOnDisk().payload.record(record.id))
        #expect(purged.isTombstone)
        #expect(purged.fields.isEmpty)
    }

    @Test func emptyTrashPurgesOnlyTrashedRecords() async throws {
        let device = try await TestDevice.withVault()
        let kept = try device.add(login("Kept"))
        let gone = try device.add(login("Gone"))
        device.model.trash(gone.id)

        device.model.emptyTrash()

        #expect(device.model.payload?.record(gone.id)?.isTombstone == true)
        #expect(device.model.payload?.record(kept.id)?.isActive == true)
    }

    @Test func actionsThatChangeNothingDoNotRewriteTheVault() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        let backups = device.model.repository.listBackups().count
        let file = try device.model.repository.readVault()

        device.model.restore(record.id)  // not in the trash
        device.model.purge(UUID())       // no such record
        device.model.emptyTrash()        // trash is empty

        #expect(try device.model.repository.readVault() == file)
        #expect(device.model.repository.listBackups().count == backups)
        #expect(device.model.alertMessage == nil)
    }

    @Test func aFailedActionShowsAnAlertAndKeepsTheVault() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))

        withReadOnlyDirectory(device.directory) {
            device.model.trash(record.id)
        }

        #expect(device.model.alertMessage != nil)
        #expect(device.model.payload?.record(record.id)?.isActive == true)
    }

    @Test func anEditAfterReceivingAFutureDatedVersionStillWins() async throws {
        // A device whose clock was ahead dated its version days in the future; a later edit
        // here must still be the newest version.
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        var peer = try #require(device.model.vault)  // a copy of the same vault, e.g. on another device
        try peer.update { payload in
            let i = try! #require(payload.records.firstIndex { $0.id == record.id })
            payload.records[i].title = "From the future"
            payload.records[i].modifiedAt = Date().addingTimeInterval(10 * 86400)
        }
        _ = try device.model.mergeFromPeer(file: peer.sealed())
        let merged = try #require(device.model.payload?.record(record.id))
        #expect(merged.title == "From the future")

        device.model.edit(merged)
        var draft = merged
        draft.title = "Edited now"
        try device.model.save(draft, in: #require(device.model.presentation.editing))

        let saved = try #require(device.model.payload?.record(record.id))
        #expect(saved.title == "Edited now")
        #expect(saved.modifiedAt > merged.modifiedAt)
    }
}

/// Runs `body` while `directory` cannot be written to.
func withReadOnlyDirectory<T>(_ directory: URL, _ body: () throws -> T) rethrows -> T {
    let manager = FileManager.default
    try? manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
    return try body()
}
