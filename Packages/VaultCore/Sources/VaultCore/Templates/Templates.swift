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

    /// Hidden until revealed.
    public var isConcealed: Bool { self == .password || self == .pin || self == .cardNumber }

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
    /// SF Symbol name.
    public let icon: String
    public let fields: [TemplateField]

    public func field(_ id: String) -> TemplateField? { fields.first { $0.id == id } }
}

/// Built-in templates (DESIGN.md §5). Rule: a new version may add fields but never
/// remove or rename existing field IDs.
public enum Templates {
    public static let card = RecordTemplate(
        id: "card", version: 1, name: "Credit Card", icon: "creditcard",
        fields: [
            TemplateField("number", "Card Number", .cardNumber),
            TemplateField("expiration", "Expiration", .monthYear),
            TemplateField("securityCode", "Security Code", .pin),
            TemplateField("pin", "PIN", .pin),
            TemplateField("cardholderName", "Name on Card", .text),
            TemplateField("notes", "Notes", .multiline),
        ]
    )

    public static let login = RecordTemplate(
        id: "login", version: 1, name: "Login", icon: "person.badge.key",
        fields: [
            TemplateField("username", "Username", .text),
            TemplateField("password", "Password", .password),
            TemplateField("website", "Website", .url),
            TemplateField("notes", "Notes", .multiline),
        ]
    )

    public static let password = RecordTemplate(
        id: "password", version: 1, name: "Password", icon: "key",
        fields: [
            TemplateField("password", "Password", .password),
            TemplateField("notes", "Notes", .multiline),
        ]
    )

    public static let note = RecordTemplate(
        id: "note", version: 1, name: "Note", icon: "note.text",
        fields: [
            TemplateField("notes", "Notes", .multiline),
        ]
    )

    public static let all: [RecordTemplate] = [login, card, password, note]

    /// Template for an ID; unknown IDs (from newer versions) fall back to a generic template
    /// with no predefined fields, so every stored value is still shown.
    public static func template(for id: String) -> RecordTemplate {
        all.first { $0.id == id }
            ?? RecordTemplate(id: id, version: 0, name: id, icon: "questionmark.square.dashed", fields: [])
    }
}
