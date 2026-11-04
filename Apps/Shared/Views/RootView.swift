import SwiftUI
import VaultCore

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .needsSetup: CreateVaultView()
            case .locked: UnlockView()
            case .unlocked: MainView()
            }
        }
        .animation(.default, value: model.phase)
        .alert("Hesperides", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

/// App mark used on the lock and setup screens.
struct AppMark: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56, weight: .regular))
                .foregroundStyle(.orange.gradient)
                .symbolRenderingMode(.hierarchical)
            Text("Hesperides")
                .font(.largeTitle.weight(.semibold))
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
                .frame(width: 64, alignment: .trailing)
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
