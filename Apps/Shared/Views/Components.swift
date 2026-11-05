import AppCore
import SwiftUI
import VaultCore

/// Runs one async operation at a time for a form: tracks "busy" and the last error message.
@Observable
final class AsyncAction {
    private(set) var isRunning = false
    var error: String?

    /// Starts `operation` unless one is already running. Errors end up in `error`.
    func run(_ operation: @escaping () async throws -> Void) {
        guard !isRunning else { return }
        isRunning = true
        error = nil
        Task {
            defer { isRunning = false }
            do { try await operation() } catch { self.error = error.localizedDescription }
        }
    }
}

/// App mark used on the lock and setup screens.
struct AppMark: View {
    @ScaledMetric(relativeTo: .largeTitle) private var symbolSize = 56.0

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(.orange.gradient)
                .symbolRenderingMode(.hierarchical)
            Text("Hesperides")
                .font(.largeTitle.weight(.semibold))
        }
    }
}

/// "New master password" + strength meter + "repeat" + mismatch hint.
struct NewPasswordFields: View {
    let label: String
    @Binding var password: String
    @Binding var confirmation: String
    var onSubmit: () -> Void = {}
    /// Accessibility identifiers of the two fields (for UI tests).
    var identifiers = (password: AccessibilityID.createPassword, confirmation: AccessibilityID.createConfirmation)

    static func isComplete(_ password: String, _ confirmation: String) -> Bool {
        !password.isEmpty && password == confirmation
    }

    var body: some View {
        SecureField(label, text: $password)
            .masterPasswordEntry()
            .accessibilityIdentifier(identifiers.password)
        StrengthMeter(password: password)
        SecureField("Repeat \(label.lowercased())", text: $confirmation)
            .masterPasswordEntry()
            .accessibilityIdentifier(identifiers.confirmation)
            .onSubmit(onSubmit)
        if !confirmation.isEmpty && password != confirmation {
            Text("Passwords don't match.").font(.caption).foregroundStyle(.red)
        }
    }
}

struct StrengthMeter: View {
    let password: String

    var body: some View {
        let strength = PasswordStrength.estimate(password)
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(PasswordStrength.allCases.dropFirst(), id: \.self) { level in
                    Capsule()
                        .fill(strength >= level ? color(strength) : Color.secondary.opacity(0.2))
                        .frame(height: 4)
                }
            }
            Text(password.isEmpty ? " " : strength.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Password strength: \(strength.label)")
    }

    private func color(_ s: PasswordStrength) -> Color {
        switch s {
        case .veryWeak, .weak: .red
        case .fair: .orange
        case .good: .yellow
        case .strong: .green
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

extension View {
    /// A simple alert driven by an optional message (each sheet has its own, because an alert
    /// on the root view may not appear while a sheet is shown).
    /// Shows `model.alertMessage`. Attached to the root view (only while no sheet covers it)
    /// and to the sheets that can cause errors, so the message is never hidden by a sheet.
    func appAlert(_ model: AppModel, enabled: Bool = true) -> some View {
        errorAlert(Binding(get: { enabled ? model.alertMessage : nil }, set: { model.alertMessage = $0 }))
    }

    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Hesperides", isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
