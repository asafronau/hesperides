import Foundation

/// Card-number helpers shared by the apps (display only; values are stored as digits).
public enum CardNumber {
    /// Below this many digits the checksum hint is not shown.
    public static let minimumCheckedLength = 12

    /// The ASCII digits in `value` ("²" or "①" are not card digits).
    public static func digits(_ value: String) -> String { value.filter { $0.isASCII && $0.isNumber } }

    /// "4111 1111 1111 1111"
    public static func grouped(_ value: String) -> String {
        let d = Array(digits(value))
        return stride(from: 0, to: d.count, by: 4).map { String(d[$0..<min($0 + 4, d.count)]) }.joined(separator: " ")
    }

    /// "•••• 1111", or only bullets when there are too few digits to show any.
    public static func masked(_ value: String) -> String {
        let d = digits(value)
        return d.count > 4 ? "•••• " + d.suffix(4) : "••••••••"
    }

    /// Luhn checksum.
    public static func isLuhnValid(_ value: String) -> Bool {
        let nums = digits(value).compactMap(\.wholeNumberValue)
        guard !nums.isEmpty else { return false }
        let sum = nums.reversed().enumerated().reduce(0) { acc, pair in
            let (i, d) = pair
            guard i % 2 == 1 else { return acc + d }
            let doubled = d * 2
            return acc + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0
    }

    /// True when the number is long enough to check and fails the checksum.
    public static func looksMistyped(_ value: String) -> Bool {
        digits(value).count >= minimumCheckedLength && !isLuhnValid(value)
    }
}

public enum WebAddress {
    /// A URL that is safe to open in the browser: http(s) only; a missing scheme means https.
    /// Anything else (javascript:, file:, custom app schemes) gives nil.
    public static func openableURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host() != nil
        else { return nil }
        return url
    }
}

extension Record {
    /// One non-empty value to show, in display order.
    public struct DisplayField: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let value: String
        public let kind: FieldKind
    }

    /// Values of fields this app version doesn't know: shown as secrets, since their meaning
    /// is unknown.
    public static let unknownFieldKind: FieldKind = .password

    public var displayTitle: String { title.isEmpty ? "Untitled" : title }

    /// Template fields, then fields unknown to this version, then custom fields; empty values skipped.
    public var displayFields: [DisplayField] {
        var rows: [DisplayField] = []
        for field in template.fields where !value(field.id).isEmpty {
            rows.append(DisplayField(id: field.id, label: field.label, value: value(field.id), kind: field.kind))
        }
        for id in unknownFieldIDs where !value(id).isEmpty {
            rows.append(DisplayField(id: "unknown-\(id)", label: id, value: value(id), kind: Self.unknownFieldKind))
        }
        for field in customFields where !field.value.isEmpty {
            rows.append(DisplayField(id: field.id.uuidString, label: field.label.isEmpty ? "Field" : field.label,
                                     value: field.value, kind: field.kind))
        }
        return rows
    }

    /// The dates shown with a record: when it was added, last modified (if later) and its
    /// password last changed (if ever).
    public var history: [(label: String, date: Date)] {
        var rows: [(label: String, date: Date)] = [("Added", createdAt)]
        if modifiedAt != createdAt { rows.append(("Last modified", modifiedAt)) }
        if let passwordChangedAt { rows.append(("Password changed", passwordChangedAt)) }
        return rows
    }

    /// When a record in Recently Deleted will be removed for good.
    public var permanentDeletionDate: Date? {
        guard isTrashed, let trashedAt else { return nil }
        return VaultPayload.expiryDate(trashedAt: trashedAt)
    }
}
