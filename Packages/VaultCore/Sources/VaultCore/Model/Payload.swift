import Foundation

public struct GeneratorOptions: Equatable, Hashable, Sendable, Codable {
    public static let lengthRange = 4...32
    public static let defaultSpecialAllowlist = "!@#$%^&*()-_=+[]{};:,.<>?/~"

    public var length: Int = 16
    public var letters = true
    public var digits = true
    public var special = true
    public var specialAllowlist = GeneratorOptions.defaultSpecialAllowlist
    var extras: [String: JSONValue] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey, CaseIterable { case length, letters, digits, special, specialAllowlist }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? defaults.length
        letters = try c.decodeIfPresent(Bool.self, forKey: .letters) ?? defaults.letters
        digits = try c.decodeIfPresent(Bool.self, forKey: .digits) ?? defaults.digits
        special = try c.decodeIfPresent(Bool.self, forKey: .special) ?? defaults.special
        specialAllowlist = try c.decodeIfPresent(String.self, forKey: .specialAllowlist) ?? defaults.specialAllowlist
        extras = try Extras.decode(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(length, forKey: .length)
        try c.encode(letters, forKey: .letters)
        try c.encode(digits, forKey: .digits)
        try c.encode(special, forKey: .special)
        try c.encode(specialAllowlist, forKey: .specialAllowlist)
        try Extras.encode(extras, to: encoder)
    }
}

public struct VaultSettings: Equatable, Sendable, Codable {
    public static let autoLockChoices = [60, 120, 300, 600, 900, 1800, 3600]
    public static let clipboardClearChoices = [10, 20, 30, 60, 90, 120]

    public var autoLockSeconds = 300
    public var clipboardClearSeconds = 30
    public var generator = GeneratorOptions()
    var extras: [String: JSONValue] = [:]

    public init() {}

    static func clamp(_ value: Int, to choices: [Int]) -> Int {
        min(max(value, choices.min() ?? value), choices.max() ?? value)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case autoLockSeconds, clipboardClearSeconds, generator }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        // Clamped to the offered range, so an odd value can't lock the vault on every check
        // or keep it open forever.
        autoLockSeconds = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .autoLockSeconds) ?? defaults.autoLockSeconds,
                                     to: Self.autoLockChoices)
        clipboardClearSeconds = Self.clamp(try c.decodeIfPresent(Int.self, forKey: .clipboardClearSeconds) ?? defaults.clipboardClearSeconds,
                                           to: Self.clipboardClearChoices)
        generator = try c.decodeIfPresent(GeneratorOptions.self, forKey: .generator) ?? defaults.generator
        extras = try Extras.decode(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(autoLockSeconds, forKey: .autoLockSeconds)
        try c.encode(clipboardClearSeconds, forKey: .clipboardClearSeconds)
        try c.encode(generator, forKey: .generator)
        try Extras.encode(extras, to: encoder)
    }
}

/// The decrypted vault contents (VAULT_FORMAT.md §5).
public struct VaultPayload: Equatable, Sendable, Codable {
    public static let currentSchemaVersion = 1

    public internal(set) var schemaVersion: Int
    public internal(set) var vaultID: UUID
    public var createdAt: Date
    public var settings: VaultSettings
    /// User-defined templates (future). Opaque in schema v1; preserved as-is.
    public var templates: [JSONValue]
    public var records: [Record]
    var extras: [String: JSONValue] = [:]

    public init(vaultID: UUID, now: Date = .nowMilliseconds()) {
        schemaVersion = Self.currentSchemaVersion
        self.vaultID = vaultID
        createdAt = now
        settings = VaultSettings()
        templates = []
        records = []
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion
        case vaultID = "vaultId"
        case createdAt, settings, templates, records
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion >= 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c, debugDescription: "schemaVersion must be at least 1")
        }
        vaultID = try c.decode(UUID.self, forKey: .vaultID)
        createdAt = try c.decodeDate(.createdAt)
        settings = try c.decodeIfPresent(VaultSettings.self, forKey: .settings) ?? VaultSettings()
        templates = try c.decodeIfPresent([JSONValue].self, forKey: .templates) ?? []
        records = try c.decodeIfPresent([Record].self, forKey: .records) ?? []
        extras = try Extras.decode(from: decoder, known: CodingKeys.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(vaultID, forKey: .vaultID)
        try c.encodeDate(createdAt, forKey: .createdAt)
        try c.encode(settings, forKey: .settings)
        try c.encode(templates, forKey: .templates)
        try c.encode(records, forKey: .records)
        try Extras.encode(extras, to: encoder)
    }

    func encoded() -> Data {
        try! VaultFile.jsonEncoder.encode(self)  // all members are always encodable
    }

    static func decode(_ json: Data) throws(VaultError) -> VaultPayload {
        let payload: VaultPayload
        do {
            payload = try JSONDecoder().decode(VaultPayload.self, from: json)
        } catch {
            throw .payloadCorrupted
        }
        // Record IDs, and custom-field IDs within a record, must be unique: merging, editing
        // and the UI (list identity) rely on it.
        guard Set(payload.records.map(\.id)).count == payload.records.count,
              payload.records.allSatisfy({ Set($0.customFields.map(\.id)).count == $0.customFields.count })
        else { throw .payloadCorrupted }
        return payload
    }
}
