import Foundation

public struct CustomField: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public var label: String
    public var kind: FieldKind
    public var value: String
    var extras: [String: JSONValue] = [:]

    public init(id: UUID = UUID(), label: String, kind: FieldKind, value: String = "") {
        self.id = id
        self.label = label
        self.kind = kind
        self.value = value
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, label, kind, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        kind = try c.decode(FieldKind.self, forKey: .kind)
        value = try c.decode(String.self, forKey: .value)
        extras = try Extras.decode(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(kind, forKey: .kind)
        try c.encode(value, forKey: .value)
        try Extras.encode(extras, to: encoder)
    }
}

public struct Record: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public var templateID: String
    public var templateVersion: Int
    public var title: String
    public var favorite: Bool
    /// Values keyed by template field ID. Unknown IDs are preserved.
    public var fields: [String: String]
    public var customFields: [CustomField]
    public var createdAt: Date
    /// Any change, including favoriting; also the merge clock (VAULT_FORMAT.md §7).
    public var modifiedAt: Date
    /// When a password field last changed after the record was created; nil if never.
    public var passwordChangedAt: Date?
    /// Set while the record is in Recently Deleted (restorable).
    public var trashedAt: Date?
    /// Set when the record is a tombstone (contents wiped, kept for sync).
    public var deletedAt: Date?
    var extras: [String: JSONValue] = [:]

    public init(
        id: UUID = UUID(),
        template: RecordTemplate,
        title: String,
        fields: [String: String] = [:],
        customFields: [CustomField] = [],
        favorite: Bool = false,
        now: Date = .nowMilliseconds()
    ) {
        self.id = id
        self.templateID = template.id
        self.templateVersion = template.version
        self.title = title
        self.favorite = favorite
        self.fields = fields
        self.customFields = customFields
        self.createdAt = now
        self.modifiedAt = now
    }

    public var template: RecordTemplate { Templates.template(for: templateID) }
    public var isActive: Bool { trashedAt == nil && deletedAt == nil }
    public var isTrashed: Bool { trashedAt != nil && deletedAt == nil }
    public var isTombstone: Bool { deletedAt != nil }

    public func value(_ fieldID: String) -> String { fields[fieldID] ?? "" }

    /// Field IDs present in `fields` that the template does not define (e.g. from a newer version).
    public var unknownFieldIDs: [String] {
        let known = Set(template.fields.map(\.id))
        return fields.keys.filter { !known.contains($0) }.sorted()
    }

    /// Case-insensitive match on title and non-concealed values.
    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(q) { return true }
        for field in template.fields where field.kind.isSearchable {
            if value(field.id).localizedCaseInsensitiveContains(q) { return true }
        }
        for field in customFields where field.kind.isSearchable {
            if field.label.localizedCaseInsensitiveContains(q) || field.value.localizedCaseInsensitiveContains(q) { return true }
        }
        return false
    }

    /// The record as it should be stored after editing: title trimmed, empty values of
    /// template fields dropped (values of unknown fields are kept untouched), card numbers
    /// reduced to digits.
    public func normalizedForSave() -> Record {
        var record = self
        record.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let templateFields = template.fields
        for field in templateFields where field.kind == .cardNumber {
            if let value = record.fields[field.id] { record.fields[field.id] = CardNumber.digits(value) }
        }
        let known = Set(templateFields.map(\.id))
        record.fields = record.fields.filter { !known.contains($0.key) || !$0.value.isEmpty }
        return record
    }

    /// Values of password-kind fields (template and custom), keyed by field ID.
    var passwordValues: [String: String] {
        var values: [String: String] = [:]
        for field in template.fields where field.kind == .password {
            if let value = fields[field.id], !value.isEmpty { values[field.id] = value }
        }
        for field in customFields where field.kind == .password && !field.value.isEmpty {
            values[field.id.uuidString] = field.value
        }
        return values
    }

    /// Turns the record into a tombstone: contents wiped; identity and timestamps
    /// (including `trashedAt`, used by the merge rule) are kept.
    mutating func makeTombstone(at date: Date) {
        title = ""
        favorite = false
        fields = [:]
        customFields = []
        extras = [:]
        passwordChangedAt = nil
        deletedAt = date
        modifiedAt = date
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id
        case templateID = "templateId"
        case templateVersion, title, favorite, fields, customFields
        case createdAt, modifiedAt, passwordChangedAt, trashedAt, deletedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        templateID = try c.decode(String.self, forKey: .templateID)
        templateVersion = try c.decode(Int.self, forKey: .templateVersion)
        title = try c.decode(String.self, forKey: .title)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        fields = try c.decodeIfPresent([String: String].self, forKey: .fields) ?? [:]
        customFields = try c.decodeIfPresent([CustomField].self, forKey: .customFields) ?? []
        createdAt = try c.decodeDate(.createdAt)
        modifiedAt = try c.decodeDate(.modifiedAt)
        passwordChangedAt = try c.decodeDateIfPresent(.passwordChangedAt)
        trashedAt = try c.decodeDateIfPresent(.trashedAt)
        deletedAt = try c.decodeDateIfPresent(.deletedAt)
        extras = try Extras.decode(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(templateID, forKey: .templateID)
        try c.encode(templateVersion, forKey: .templateVersion)
        try c.encode(title, forKey: .title)
        try c.encode(favorite, forKey: .favorite)
        try c.encode(fields, forKey: .fields)
        try c.encode(customFields, forKey: .customFields)
        try c.encodeDate(createdAt, forKey: .createdAt)
        try c.encodeDate(modifiedAt, forKey: .modifiedAt)
        // Optional member (added after v1 shipped): omitted rather than null when unset.
        if let passwordChangedAt { try c.encodeDate(passwordChangedAt, forKey: .passwordChangedAt) }
        try c.encodeDateOrNull(trashedAt, forKey: .trashedAt)
        try c.encodeDateOrNull(deletedAt, forKey: .deletedAt)
        try Extras.encode(extras, to: encoder)
    }
}
