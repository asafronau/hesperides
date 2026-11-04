import SwiftUI
import VaultCore

extension RecordTemplate {
    var tint: Color {
        switch id {
        case Templates.login.id: .blue
        case Templates.card.id: .green
        case Templates.password.id: .orange
        case Templates.note.id: .yellow
        default: .gray
        }
    }

    var pluralName: String {
        switch id {
        case Templates.login.id: "Logins"
        case Templates.card.id: "Credit Cards"
        case Templates.password.id: "Passwords"
        case Templates.note.id: "Notes"
        default: name
        }
    }
}

struct TemplateIcon: View {
    let template: RecordTemplate
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: template.icon)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(template.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }
}

enum Formatting {
    static let masked = "••••••••"

    static func cardNumberGrouped(_ digits: String) -> String {
        let clean = digits.filter(\.isNumber)
        return stride(from: 0, to: clean.count, by: 4).map { i -> String in
            let start = clean.index(clean.startIndex, offsetBy: i)
            let end = clean.index(start, offsetBy: 4, limitedBy: clean.endIndex) ?? clean.endIndex
            return String(clean[start..<end])
        }.joined(separator: " ")
    }

    static func cardNumberMasked(_ digits: String) -> String {
        let clean = digits.filter(\.isNumber)
        guard clean.count > 4 else { return masked }
        return "•••• " + clean.suffix(4)
    }

    /// Luhn checksum, shown as a hint only.
    static func luhnValid(_ digits: String) -> Bool {
        let nums = digits.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard nums.count >= 12 else { return false }
        let sum = nums.reversed().enumerated().reduce(0) { acc, pair in
            let (i, d) = pair
            if i % 2 == 1 { let x = d * 2; return acc + (x > 9 ? x - 9 : x) }
            return acc + d
        }
        return sum % 10 == 0
    }

    static func maskedValue(_ value: String, kind: FieldKind) -> String {
        kind == .cardNumber ? cardNumberMasked(value) : masked
    }

    static func displayValue(_ value: String, kind: FieldKind) -> String {
        kind == .cardNumber ? cardNumberGrouped(value) : value
    }

    /// Short secondary line for list rows.
    static func subtitle(for record: Record) -> String {
        switch record.templateID {
        case Templates.login.id:
            let user = record.value("username")
            return user.isEmpty ? record.value("website") : user
        case Templates.card.id:
            let number = record.value("number")
            return number.isEmpty ? record.value("cardholderName") : cardNumberMasked(number)
        default:
            return record.value("notes").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        }
    }
}

/// Transient message shown at the bottom of the window.
struct ToastView: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "checkmark.circle.fill")
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
