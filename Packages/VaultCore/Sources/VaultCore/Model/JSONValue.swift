import Foundation

/// An arbitrary JSON value, used to carry members this app version does not understand
/// so they survive a load/save round trip (VAULT_FORMAT.md §5, forward compatibility).
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Helpers for types that keep unknown JSON members in an `extras` dictionary.
enum Extras {
    static func decode<K: CodingKey & CaseIterable>(from decoder: any Decoder, known: K.Type) throws -> [String: JSONValue] {
        let knownNames = Set(K.allCases.map(\.stringValue))
        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        var extras: [String: JSONValue] = [:]
        for key in all.allKeys where !knownNames.contains(key.stringValue) {
            extras[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        return extras
    }

    static func encode(_ extras: [String: JSONValue], to encoder: any Encoder) throws {
        guard !extras.isEmpty else { return }
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        for (key, value) in extras { try c.encode(value, forKey: AnyCodingKey(key)) }
    }
}

extension Date {
    /// Valid on-disk timestamps: 1970-01-01 to 9999-12-31 (VAULT_FORMAT.md §5). Bounding them
    /// keeps arithmetic and re-encoding safe for any file that decodes.
    static let maximumTimestamp: Int64 = 253_402_300_799_999
    static let timestampRange: ClosedRange<Int64> = 0...maximumTimestamp

    /// Integer milliseconds since the Unix epoch (the on-disk timestamp format), clamped to
    /// `timestampRange`.
    public var unixMilliseconds: Int64 {
        let ms = (timeIntervalSince1970 * 1000).rounded(.down)
        guard ms.isFinite else { return 0 }
        return Int64(min(max(ms, 0), Double(Self.maximumTimestamp)))
    }

    public init(unixMilliseconds ms: Int64) {
        self.init(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// Current time truncated to whole milliseconds, so values round-trip through the file exactly.
    public static func nowMilliseconds() -> Date {
        Date(unixMilliseconds: Date().unixMilliseconds)
    }
}

extension KeyedDecodingContainer {
    func decodeDate(_ key: Key) throws -> Date {
        try Self.checkedDate(decode(Int64.self, forKey: key), key: key, in: self)
    }

    func decodeDateIfPresent(_ key: Key) throws -> Date? {
        try decodeIfPresent(Int64.self, forKey: key).map { try Self.checkedDate($0, key: key, in: self) }
    }

    private static func checkedDate(_ ms: Int64, key: Key, in container: Self) throws -> Date {
        guard Date.timestampRange.contains(ms) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "timestamp out of range")
        }
        return Date(unixMilliseconds: ms)
    }
}

extension KeyedEncodingContainer {
    mutating func encodeDate(_ date: Date, forKey key: Key) throws {
        try encode(date.unixMilliseconds, forKey: key)
    }

    /// Encodes `null` for nil, as the format spells out explicit nulls.
    mutating func encodeDateOrNull(_ date: Date?, forKey key: Key) throws {
        if let date { try encode(date.unixMilliseconds, forKey: key) } else { try encodeNil(forKey: key) }
    }
}
