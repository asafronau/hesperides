import Foundation
import Testing
@testable import VaultCore

@Suite struct DisplayTests {
    @Test func cardNumbers() {
        #expect(CardNumber.grouped("4111111111111111") == "4111 1111 1111 1111")
        #expect(CardNumber.grouped("4111 1111-11") == "4111 1111 11")
        #expect(CardNumber.masked("4111111111111111") == "•••• 1111")
        #expect(CardNumber.masked("123") == "••••••••")
        #expect(CardNumber.isLuhnValid("4111 1111 1111 1111"))
        #expect(!CardNumber.isLuhnValid("4111 1111 1111 1112"))
        #expect(CardNumber.looksMistyped("4111 1111 1111 1112"))
        #expect(!CardNumber.looksMistyped("4111 1112"))  // too short to judge
    }

    @Test func onlyWebURLsAreOpenable() {
        #expect(WebAddress.openableURL("example.com")?.absoluteString == "https://example.com")
        #expect(WebAddress.openableURL("  http://example.com/login ")?.scheme == "http")
        #expect(WebAddress.openableURL("javascript:alert(1)") == nil)
        #expect(WebAddress.openableURL("file:///etc/passwd") == nil)
        #expect(WebAddress.openableURL("myapp://do-something") == nil)
        #expect(WebAddress.openableURL("") == nil)
    }

    @Test func displayFieldsOrderAndConcealUnknownFields() {
        var r = Record(template: Templates.login, title: "", fields: [
            Templates.FieldID.username: "user", Templates.FieldID.notes: "", "futureSecret": "s3cret",
        ])
        r.customFields = [CustomField(label: "", kind: .text, value: "extra"), CustomField(label: "Empty", kind: .text, value: "")]
        let rows = r.displayFields
        #expect(rows.map(\.label) == ["Username", "futureSecret", "Field"])
        #expect(rows[1].kind.isConcealed)
        #expect(r.displayTitle == "Untitled")
    }

    @Test func permanentDeletionDateOnlyForTrashedRecords() {
        var p = VaultPayload(vaultID: UUID())
        let r = sampleLogin()
        let t0 = Date(unixMilliseconds: 1_000_000_000_000)
        p.upsert(r, now: t0)
        #expect(p.record(r.id)?.permanentDeletionDate == nil)
        p.trash(r.id, now: t0)
        #expect(p.record(r.id)?.permanentDeletionDate == t0.addingTimeInterval(VaultPayload.trashRetention))
    }
}

@Suite struct TemplateTests {
    @Test func everyTemplateIsNamedAndFindable() {
        for template in Templates.all {
            #expect(!template.name.isEmpty && !template.pluralName.isEmpty && !template.icon.isEmpty)
            #expect(Templates.template(for: template.id) == template)
            #expect(!template.fields.isEmpty)
        }
        // Unknown templates (from a newer version) still get a usable stand-in.
        let unknown = Templates.template(for: "future-template")
        #expect(unknown.id == "future-template")
        #expect(!unknown.name.isEmpty)
    }

    @Test func fieldKinds() {
        for kind in FieldKind.customFieldKinds + [.cardNumber, .monthYear] {
            #expect(!kind.displayName.isEmpty)
        }
        #expect(FieldKind.password.isConcealed && FieldKind.pin.isConcealed && FieldKind.cardNumber.isConcealed)
        #expect(!FieldKind.text.isConcealed && !FieldKind.url.isConcealed && !FieldKind.multiline.isConcealed)
        // Unknown kinds are treated as secret: never shown or searched by accident.
        let unknown = FieldKind(rawValue: "future-kind")
        #expect(unknown.isConcealed && !unknown.isSearchable)
    }
}
