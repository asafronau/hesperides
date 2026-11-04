import Foundation

/// How a field is displayed, edited and protected. Open set: unknown kinds from newer
/// versions are preserved and rendered as plain text.
public struct FieldKind: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let text = FieldKind(rawValue: "text")
    public static let multiline = FieldKind(rawValue: "multiline")
    public static let password = FieldKind(rawValue: "password")
    public static let pin = FieldKind(rawValue: "pin")
    public static let cardNumber = FieldKind(rawValue: "cardNumber")
    public static let monthYear = FieldKind(rawValue: "monthYear")
    public static let url = FieldKind(rawValue: "url")
    public static let email = FieldKind(rawValue: "email")

    /// Kinds offered when adding a custom field.
    public static let customFieldKinds: [FieldKind] = [.text, .password, .pin, .multiline, .url, .email]

    /// Kinds known to hold nothing secret.
    static let plainKinds: Set<FieldKind> = [.text, .multiline, .monthYear, .url, .email]

    /// Hidden until revealed. Unknown kinds (from a newer version) are treated as secret.
    public var isConcealed: Bool { !Self.plainKinds.contains(self) }

    /// Included in search. Concealed values are never searched.
    public var isSearchable: Bool { !isConcealed }

    public var displayName: String {
        switch self {
        case .text: "Text"
        case .multiline: "Notes"
        case .password: "Password"
        case .pin: "PIN"
        case .cardNumber: "Card Number"
        case .monthYear: "Month/Year"
        case .url: "URL"
        case .email: "Email"
        default: rawValue
        }
    }
}

public struct TemplateField: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let kind: FieldKind

    public init(_ id: String, _ label: String, _ kind: FieldKind) {
        self.id = id
        self.label = label
        self.kind = kind
    }
}

public struct RecordTemplate: Identifiable, Hashable, Sendable {
    public let id: String
    public let version: Int
    public let name: String
    /// Plural, for lists ("Logins").
    public let pluralName: String
    /// SF Symbol name.
    public let icon: String
    public let fields: [TemplateField]

    public func field(_ id: String) -> TemplateField? { fields.first { $0.id == id } }
}

/// Built-in templates (DESIGN.md §5). Rule: a new version may add fields but never
/// remove or rename existing field IDs.
public enum Templates {
    /// Field IDs of the built-in templates. They are part of the file format: never rename them.
    public enum FieldID {
        public static let number = "number"
        public static let expiration = "expiration"
        public static let securityCode = "securityCode"
        public static let pin = "pin"
        public static let cardholderName = "cardholderName"
        public static let username = "username"
        public static let password = "password"
        public static let website = "website"
        public static let notes = "notes"
    }

    public static let card = RecordTemplate(
        id: "card", version: 1, name: "Credit Card", pluralName: "Credit Cards", icon: "creditcard",
        fields: [
            TemplateField(FieldID.number, "Card Number", .cardNumber),
            TemplateField(FieldID.expiration, "Expiration", .monthYear),
            TemplateField(FieldID.securityCode, "Security Code", .pin),
            TemplateField(FieldID.pin, "PIN", .pin),
            TemplateField(FieldID.cardholderName, "Name on Card", .text),
            TemplateField(FieldID.notes, "Notes", .multiline),
        ]
    )

    public static let login = RecordTemplate(
        id: "login", version: 1, name: "Login", pluralName: "Logins", icon: "person.badge.key",
        fields: [
            TemplateField(FieldID.username, "Username", .text),
            TemplateField(FieldID.password, "Password", .password),
            TemplateField(FieldID.website, "Website", .url),
            TemplateField(FieldID.notes, "Notes", .multiline),
        ]
    )

    public static let password = RecordTemplate(
        id: "password", version: 1, name: "Password", pluralName: "Passwords", icon: "key",
        fields: [
            TemplateField(FieldID.password, "Password", .password),
            TemplateField(FieldID.notes, "Notes", .multiline),
        ]
    )

    public static let note = RecordTemplate(
        id: "note", version: 1, name: "Note", pluralName: "Notes", icon: "note.text",
        fields: [
            TemplateField(FieldID.notes, "Notes", .multiline),
        ]
    )

    public static let all: [RecordTemplate] = [login, card, password, note]

    /// Template for an ID; unknown IDs (from newer versions) fall back to a generic template
    /// with no predefined fields, so every stored value is still shown.
    public static func template(for id: String) -> RecordTemplate {
        all.first { $0.id == id }
            ?? RecordTemplate(id: id, version: 0, name: id, pluralName: id, icon: "questionmark.square.dashed", fields: [])
    }
}
