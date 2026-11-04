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

extension Record {
    /// Short secondary line for list rows (never a secret).
    var listSubtitle: String {
        switch templateID {
        case Templates.login.id:
            let user = value(Templates.FieldID.username)
            return user.isEmpty ? value(Templates.FieldID.website) : user
        case Templates.card.id:
            let number = value(Templates.FieldID.number)
            return number.isEmpty ? value(Templates.FieldID.cardholderName) : CardNumber.masked(number)
        default:
            return value(Templates.FieldID.notes).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        }
    }
}

extension FieldKind {
    /// What to show for a hidden value.
    func masked(_ value: String) -> String {
        self == .cardNumber ? CardNumber.masked(value) : "••••••••"
    }

    /// What to show for a revealed value.
    func displayed(_ value: String) -> String {
        self == .cardNumber ? CardNumber.grouped(value) : value
    }

    /// What goes to the clipboard.
    func copyable(_ value: String) -> String {
        self == .cardNumber ? CardNumber.digits(value) : value
    }
}
