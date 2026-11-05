import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct ListTests {
    func payload() async throws -> (TestDevice, VaultPayload) {
        let device = try await TestDevice.withVault()
        try device.add(login("item 10"))
        try device.add(login("Item 2", username: "jane@example.com"))
        try device.add(note("Recovery codes"))
        let favorite = try device.add(login("Bank"))
        device.model.toggleFavorite(favorite.id)
        let trashed = try device.add(login("Old"))
        device.model.trash(trashed.id)
        return (device, try #require(device.model.payload))
    }

    @Test func sectionsListTheRightRecordsSortedLikeFinder() async throws {
        let (_, payload) = try await payload()
        #expect(payload.records(in: .all, matching: "").map(\.title) == ["Bank", "Item 2", "item 10", "Recovery codes"])
        #expect(payload.records(in: .favorites, matching: "").map(\.title) == ["Bank"])
        #expect(payload.records(in: .template(Templates.note.id), matching: "").map(\.title) == ["Recovery codes"])
        #expect(payload.records(in: .trash, matching: "").map(\.title) == ["Old"])
    }

    @Test func searchMatchesTitlesAndPlainFieldsButNotSecrets() async throws {
        let (_, payload) = try await payload()
        #expect(payload.records(in: .all, matching: "JANE").map(\.title) == ["Item 2"])
        #expect(payload.records(in: .all, matching: "fake-P4ss").isEmpty)
        #expect(payload.records(in: .trash, matching: "bank").isEmpty)
    }

    @Test func sectionTitles() {
        #expect(SidebarItem.all.title == "All Items")
        #expect(SidebarItem.trash.title == "Recently Deleted")
        #expect(SidebarItem.template(Templates.card.id).title == Templates.card.pluralName)
    }

    @Test func historyShowsOnlyMeaningfulDates() async throws {
        let device = try await TestDevice.withVault()
        let record = try device.add(login("Bank"))
        #expect(record.history.map(\.label) == ["Added"])

        device.model.edit(record)
        var draft = record
        draft.fields[Templates.FieldID.password] = "fake-new"
        try device.model.save(draft, in: #require(device.model.presentation.editing))
        let edited = try #require(device.model.payload?.record(record.id))
        #expect(edited.history.map(\.label) == ["Added", "Last modified", "Password changed"])
    }

    @Test func itemCounts() {
        #expect(itemCount(0) == "0 items")
        #expect(itemCount(1) == "1 item")
        #expect(itemCount(2) == "2 items")
    }
}
