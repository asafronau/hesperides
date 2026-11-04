import CryptoKit
import Foundation
import Testing
@testable import VaultCore

@Suite struct ForwardCompatibilityTests {
    /// Seals arbitrary payload JSON with a real key, as a newer app version would.
    func sealRaw(_ json: String, vault: UnlockedVault, password: String = "test password") throws -> Data {
        let parsed = try VaultFile.parse(try vault.sealed())
        let kek = try VaultFile.deriveKEK(password: password, parameters: parsed.header.kdf)
        let key = try VaultFile.unwrap(parsed.header.keyWrap, kek: kek, vaultId: parsed.header.vaultId)
        return VaultFile.seal(payloadJSON: Data(json.utf8), vaultKey: key, headerBytes: parsed.headerBytes, nonce: Data(repeating: 9, count: 12))
    }

    @Test func unknownMembersSurviveRoundTrip() throws {
        let vault = try makeVault()
        let id = vault.vaultID.uuidString
        let json = """
        {"schemaVersion":1,"vaultId":"\(id)","createdAt":1793750400000,"futureTop":{"a":[1,2.5,"x",null,true]},
         "settings":{"autoLockSeconds":120,"clipboardClearSeconds":30,"futureSetting":"keep",
                     "generator":{"length":20,"letters":true,"digits":false,"special":true,"specialAllowlist":"!#","futureGen":7}},
         "templates":[{"id":"custom1","name":"Custom"}],
         "records":[{"id":"0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B","templateId":"wifi","templateVersion":3,"title":"Home",
                     "favorite":true,"fields":{"ssid":"FakeNet","futureField":"v"},
                     "customFields":[{"id":"6A1B2C3D-0000-4000-8000-000000000001","label":"L","kind":"hologram","value":"v","futureCF":1}],
                     "createdAt":1793750400000,"modifiedAt":1793750400001,"trashedAt":null,"deletedAt":null,"futureRecord":{"nested":true}}]}
        """
        let file = try sealRaw(json, vault: vault)
        let opened = try UnlockedVault.open(file: file, password: "test password")
        #expect(opened.payload.settings.autoLockSeconds == 120)
        #expect(opened.payload.settings.generator.length == 20)
        let record = try #require(opened.payload.records.first)
        #expect(record.templateID == "wifi")
        #expect(record.template.fields.isEmpty)  // unknown template → generic
        #expect(record.unknownFieldIDs == ["futureField", "ssid"])
        #expect(record.customFields.first?.kind.rawValue == "hologram")

        // Save with this version and inspect the re-encoded JSON.
        let resaved = opened.payload.encoded()
        let tree = try JSONDecoder().decode(JSONValue.self, from: resaved)
        guard case .object(let top) = tree,
              case .object(let settings) = top["settings"],
              case .object(let gen) = settings["generator"],
              case .array(let records) = top["records"],
              case .object(let rec) = records.first,
              case .array(let cfs) = rec["customFields"],
              case .object(let cf) = cfs.first
        else { Issue.record("unexpected shape"); return }
        #expect(top["futureTop"] == .object(["a": .array([.int(1), .double(2.5), .string("x"), .null, .bool(true)])]))
        #expect(settings["futureSetting"] == .string("keep"))
        #expect(gen["futureGen"] == .int(7))
        #expect(rec["futureRecord"] == .object(["nested": .bool(true)]))
        #expect(cf["futureCF"] == .int(1))
        #expect(top["templates"] == .array([.object(["id": .string("custom1"), "name": .string("Custom")])]))
    }

    @Test func newerSchemaOpensReadOnly() throws {
        let vault = try makeVault()
        let json = #"{"schemaVersion":2,"vaultId":"\#(vault.vaultID.uuidString)","createdAt":0,"records":[]}"#
        let opened = try UnlockedVault.open(file: try sealRaw(json, vault: vault), password: "test password")
        #expect(opened.isReadOnly)
        #expect(throws: VaultError.readOnly) { try opened.sealed() }
    }

    @Test func payloadVaultIDMustMatchHeader() throws {
        let vault = try makeVault()
        let json = #"{"schemaVersion":1,"vaultId":"\#(UUID().uuidString)","createdAt":0,"records":[]}"#
        #expect(throws: VaultError.vaultIDMismatch) {
            try UnlockedVault.open(file: try sealRaw(json, vault: vault), password: "test password")
        }
    }

    @Test func timestampsAreIntegerMilliseconds() throws {
        var payload = VaultPayload(vaultID: UUID(), now: Date(unixMilliseconds: 1_793_750_400_123))
        payload.upsert(sampleLogin(), now: Date(unixMilliseconds: 1_793_750_400_456))
        let json = String(decoding: payload.encoded(), as: UTF8.self)
        #expect(json.contains(#""createdAt":1793750400123"#))
        #expect(json.contains(#""modifiedAt":1793750400456"#))
        #expect(json.contains(#""trashedAt":null"#))
    }
}

@Suite struct RecordLifecycleTests {
    @Test func trashRestorePurge() {
        var p = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        p.upsert(r)
        #expect(p.activeRecords.count == 1)

        p.trash(r.id)
        #expect(p.activeRecords.isEmpty)
        #expect(p.trashedRecords.count == 1)

        p.restore(r.id)
        #expect(p.activeRecords.count == 1)

        p.trash(r.id)
        p.purge(r.id)
        let tomb = try! #require(p.record(r.id))
        #expect(tomb.isTombstone)
        #expect(tomb.title.isEmpty && tomb.fields.isEmpty && tomb.customFields.isEmpty)
        #expect(p.trashedRecords.isEmpty && p.activeRecords.isEmpty)
    }

    @Test func expiredTrashBecomesTombstone() {
        var p = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        let t0 = Date(unixMilliseconds: 1_000_000_000_000)
        p.upsert(r, now: t0)
        p.trash(r.id, now: t0)
        let early = p.purgeExpiredTrash(now: t0.addingTimeInterval(29 * 86400))
        #expect(!early)
        let expired = p.purgeExpiredTrash(now: t0.addingTimeInterval(30 * 86400))
        #expect(expired)
        #expect(p.record(r.id)?.isTombstone == true)
    }

    @Test func searchSkipsConcealedValues() {
        let r = sampleLogin(title: "GitHub")
        #expect(r.matches("git"))
        #expect(r.matches("user@"))
        #expect(r.matches("example.com"))
        #expect(!r.matches("fake-P4ss"))
        #expect(r.matches(""))
    }
}

@Suite struct MergeTests {
    let t0 = Date(unixMilliseconds: 1_000_000_000_000)

    @Test func newerEditWins() {
        var local = VaultPayload(vaultID: UUID())
        var r = sampleLogin(title: "Old")
        local.upsert(r, now: t0)
        var remote = local
        r.title = "New"
        remote.upsert(r, now: t0.addingTimeInterval(10))
        let changed = local.merge(remote)
        #expect(changed == 1)
        #expect(local.record(r.id)?.title == "New")
        // Merging the older copy back changes nothing.
        var newer = local
        let older = VaultPayload(vaultID: UUID()).with(sampleRecord: r, title: "Old", at: t0)
        let unchanged = newer.merge(older)
        #expect(unchanged == 0)
    }

    @Test func tombstoneBeatsEarlierEdit() {
        var local = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        local.upsert(r, now: t0)
        var remote = local
        remote.purge(r.id, now: t0.addingTimeInterval(20))
        var edited = local.record(r.id)!
        edited.title = "Edited before delete"
        local.upsert(edited, now: t0.addingTimeInterval(10))
        local.merge(remote)
        #expect(local.record(r.id)?.isTombstone == true)
    }

    @Test func editAfterDeleteResurrects() {
        var local = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        local.upsert(r, now: t0)
        var remote = local
        local.purge(r.id, now: t0.addingTimeInterval(10))
        var edited = remote.record(r.id)!
        edited.title = "Edited after delete"
        remote.upsert(edited, now: t0.addingTimeInterval(20))
        local.merge(remote)
        #expect(local.record(r.id)?.title == "Edited after delete")
    }

    @Test func newRecordsAreAdded() {
        var local = VaultPayload(vaultID: UUID())
        var remote = VaultPayload(vaultID: UUID())
        remote.upsert(sampleLogin(title: "A"))
        remote.upsert(sampleLogin(title: "B"))
        let added = local.merge(remote)
        #expect(added == 2)
        #expect(local.activeRecords.count == 2)
    }
}

extension VaultPayload {
    func with(sampleRecord r: Record, title: String, at date: Date) -> VaultPayload {
        var copy = self
        var r = r
        r.title = title
        copy.upsert(r, now: date)
        return copy
    }
}
