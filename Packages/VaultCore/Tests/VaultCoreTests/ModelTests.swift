import CryptoKit
import Foundation
import Testing
@testable import VaultCore

@Suite struct ForwardCompatibilityTests {
    /// Seals arbitrary payload JSON with a real key, as a newer app version would.
    func sealRaw(_ json: String, vault: UnlockedVault, password: String = "test password") throws -> Data {
        let parsed = try VaultFile.parse(try vault.sealed())
        let kek = try VaultFile.deriveKEK(password: password, parameters: parsed.header.kdf)
        let key = try VaultFile.unwrap(parsed.header.keyWrap, kek: kek, vaultID: parsed.header.vaultID)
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

    @Test func duplicateRecordIDsAreRejected() throws {
        let vault = try makeVault()
        let r = #"{"id":"0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B","templateId":"note","templateVersion":1,"title":"x","createdAt":0,"modifiedAt":0}"#
        let json = #"{"schemaVersion":1,"vaultId":"\#(vault.vaultID.uuidString)","createdAt":0,"records":[\#(r),\#(r)]}"#
        #expect(throws: VaultError.payloadCorrupted) {
            try UnlockedVault.open(file: try sealRaw(json, vault: vault), password: "test password")
        }
    }

    @Test func outOfRangeTimestampsAreRejected() throws {
        let vault = try makeVault()
        let r = #"{"id":"0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B","templateId":"note","templateVersion":1,"title":"x","createdAt":0,"modifiedAt":9223372036854775807}"#
        let json = #"{"schemaVersion":1,"vaultId":"\#(vault.vaultID.uuidString)","createdAt":0,"records":[\#(r)]}"#
        #expect(throws: VaultError.payloadCorrupted) {
            try UnlockedVault.open(file: try sealRaw(json, vault: vault), password: "test password")
        }
    }

    @Test func missingSettingsFallBackToDefaults() throws {
        let settings = try JSONDecoder().decode(VaultSettings.self, from: Data(#"{"generator":{"length":20}}"#.utf8))
        #expect(settings.autoLockSeconds == VaultSettings().autoLockSeconds)
        #expect(settings.clipboardClearSeconds == VaultSettings().clipboardClearSeconds)
        #expect(settings.generator.length == 20)
        #expect(settings.generator.specialAllowlist == GeneratorOptions.defaultSpecialAllowlist)
    }

    @Test func readOnlyVaultRefusesChanges() throws {
        var vault = try makeVault()
        let json = #"{"schemaVersion":2,"vaultId":"\#(vault.vaultID.uuidString)","createdAt":0,"records":[]}"#
        var readOnly = try UnlockedVault.open(file: try sealRaw(json, vault: vault), password: "test password")
        #expect(throws: VaultError.readOnly) { try readOnly.update { $0.upsert(sampleLogin()) } }
        vault.payload.upsert(sampleLogin())
        #expect(throws: VaultError.readOnly) { try readOnly.merge(sibling: vault) }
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
    @Test func trashRestorePurge() throws {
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
        let tomb = try #require(p.record(r.id))
        #expect(tomb.isTombstone)
        #expect(tomb.title.isEmpty && tomb.fields.isEmpty && tomb.customFields.isEmpty)
        #expect(p.trashedRecords.isEmpty && p.activeRecords.isEmpty)
    }

    @Test func expiredTrashBecomesTombstone() throws {
        var p = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        let t0 = Date(unixMilliseconds: 1_000_000_000_000)
        p.upsert(r, now: t0)
        p.trash(r.id, now: t0)
        let trashedVersion = try #require(p.record(r.id))
        let early = p.purgeExpiredTrash(now: t0.addingTimeInterval(29 * 86400))
        #expect(!early)
        let expired = p.purgeExpiredTrash(now: t0.addingTimeInterval(30 * 86400))
        #expect(expired)
        let tomb = try #require(p.record(r.id))
        #expect(tomb.isTombstone && tomb.isExpiryTombstone)
        #expect(tomb.modifiedAt == trashedVersion.modifiedAt)  // keeps the trash time, so later restores elsewhere win
        #expect(tomb.deletedAt == t0.addingTimeInterval(VaultPayload.trashRetention))
    }

    @Test func normalizedForSave() {
        var r = Record(template: Templates.card, title: "  Visa \n", fields: [
            Templates.FieldID.number: "4111 1111-1111 1111", Templates.FieldID.pin: "", "futureField": "",
        ])
        r = r.normalizedForSave()
        #expect(r.title == "Visa")
        #expect(r.fields[Templates.FieldID.number] == "4111111111111111")
        #expect(r.fields[Templates.FieldID.pin] == nil)  // empty template value dropped
        #expect(r.fields["futureField"] == "")           // unknown field kept untouched
    }

    @Test func searchCoversCustomFieldsButNotSecrets() {
        var r = sampleLogin(title: "Bank")
        r.customFields = [CustomField(label: "Branch", kind: .text, value: "Main Street"),
                          CustomField(label: "Answer", kind: .password, value: "hidden-answer")]
        #expect(r.matches("main street"))
        #expect(r.matches("branch"))
        #expect(!r.matches("hidden-answer"))
    }

    @Test func unknownFieldKindsAreTreatedAsSecret() {
        #expect(FieldKind(rawValue: "hologram").isConcealed)
        #expect(!FieldKind.text.isConcealed && !FieldKind.url.isConcealed)
        #expect(FieldKind.password.isConcealed && FieldKind.pin.isConcealed && FieldKind.cardNumber.isConcealed)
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

@Suite struct TimestampTests {
    let t0 = Date(unixMilliseconds: 1_700_000_000_000)
    let t1 = Date(unixMilliseconds: 1_700_000_100_000)
    let t2 = Date(unixMilliseconds: 1_700_000_200_000)

    @Test func passwordChangeIsStampedOnlyWhenAPasswordChanges() throws {
        var payload = try makeVault().payload
        var record = sampleLogin()
        payload.upsert(record, now: t0)
        #expect(payload.record(record.id)?.passwordChangedAt == nil)
        #expect(payload.record(record.id)?.createdAt == t0)
        #expect(payload.record(record.id)?.modifiedAt == t0)

        record.title = "Renamed"
        record.fields["notes"] = "other notes"
        payload.upsert(record, now: t1)
        #expect(payload.record(record.id)?.modifiedAt == t1)
        #expect(payload.record(record.id)?.passwordChangedAt == nil)

        record = try #require(payload.record(record.id))
        record.fields["password"] = "fake-new-P4ss"
        payload.upsert(record, now: t2)
        #expect(payload.record(record.id)?.passwordChangedAt == t2)

        record = try #require(payload.record(record.id))
        record.favorite = true
        payload.upsert(record, now: t2.addingTimeInterval(60))
        #expect(payload.record(record.id)?.passwordChangedAt == t2)
    }

    @Test func customPasswordFieldsCount() throws {
        var payload = try makeVault().payload
        var record = Record(template: Templates.note, title: "Wi-Fi",
                            customFields: [CustomField(label: "Key", kind: .password, value: "fake-1"),
                                           CustomField(label: "SSID", kind: .text, value: "fake-net")])
        payload.upsert(record, now: t0)
        record.customFields[1].value = "fake-other-net"
        payload.upsert(record, now: t1)
        #expect(payload.record(record.id)?.passwordChangedAt == nil)
        record.customFields[0].value = "fake-2"
        payload.upsert(record, now: t2)
        #expect(payload.record(record.id)?.passwordChangedAt == t2)
    }

    @Test func passwordChangedAtRoundTripsAndIsOmittedWhenUnset() throws {
        var record = sampleLogin()
        let plain = String(decoding: try VaultFile.jsonEncoder.encode(record), as: UTF8.self)
        #expect(!plain.contains("passwordChangedAt"))
        record.passwordChangedAt = t1
        let decoded = try JSONDecoder().decode(Record.self, from: VaultFile.jsonEncoder.encode(record))
        #expect(decoded.passwordChangedAt == t1)
        #expect(decoded == record)
    }

    @Test func tombstonesDropPasswordChangedAt() throws {
        var payload = try makeVault().payload
        var record = sampleLogin()
        payload.upsert(record, now: t0)
        record.fields["password"] = "fake-new"
        payload.upsert(record, now: t1)
        payload.purge(record.id, now: t2)
        #expect(payload.record(record.id)?.passwordChangedAt == nil)
    }
}
