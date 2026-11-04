import SwiftUI
import VaultCore

/// Password generator (DESIGN.md §7). Options are saved to the vault when the sheet closes.
struct GeneratorSheet: View {
    enum Mode {
        case standalone
        case pick((String) -> Void)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    @State private var options = GeneratorOptions()
    @State private var password = ""
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Password Generator").font(.title2.weight(.semibold))

            HStack(spacing: 8) {
                Text(password.isEmpty ? " " : password)
                    .font(.system(.title3, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Generated password")
                Button(action: regenerate) {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Generate another")
                .accessibilityLabel("Generate another")
                .keyboardShortcut("r", modifiers: .command)
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else {
                Text(String(format: "About %.0f bits of entropy", PasswordGenerator.entropyBits(for: options)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Length")
                    Spacer()
                    Text("\(options.length)").monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(get: { Double(options.length) }, set: { options.length = Int($0.rounded()) }),
                    in: Double(GeneratorOptions.lengthRange.lowerBound)...Double(GeneratorOptions.lengthRange.upperBound),
                    step: 1
                ) {
                    Text("Length")
                } minimumValueLabel: {
                    Text("\(GeneratorOptions.lengthRange.lowerBound)").font(.caption)
                } maximumValueLabel: {
                    Text("\(GeneratorOptions.lengthRange.upperBound)").font(.caption)
                }
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Letters (a–z, A–Z)", isOn: $options.letters)
                Toggle("Numbers (0–9)", isOn: $options.digits)
                Toggle("Special characters", isOn: $options.special)
                HStack {
                    TextField("Allowed special characters", text: $options.specialAllowlist)
                        .font(.body.monospaced())
                        .textFieldStyle(.roundedBorder)
                    Button("Reset") { options.specialAllowlist = GeneratorOptions.defaultSpecialAllowlist }
                        .disabled(options.specialAllowlist == GeneratorOptions.defaultSpecialAllowlist)
                }
                .disabled(!options.special)
                .padding(.leading, 20)
            }

            HStack {
                Spacer()
                switch mode {
                case .standalone:
                    Button("Done") { close() }
                        .keyboardShortcut(.cancelAction)
                    Button("Copy") {
                        model.copy(password, label: "Password")
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
                case .pick(let use):
                    Button("Cancel", role: .cancel) { close() }
                        .keyboardShortcut(.cancelAction)
                    Button("Use Password") {
                        use(password)
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            options = model.settings.generator
            loaded = true
            regenerate()
        }
        .onChange(of: options) { _, _ in
            if loaded { regenerate() }
        }
    }

    private func regenerate() {
        do {
            password = try PasswordGenerator.generate(options)
            error = nil
        } catch {
            password = ""
            switch error {
            case .noCharacterSets: self.error = "Select at least one character type."
            case .emptySpecialAllowlist: self.error = "Enter at least one allowed special character."
            }
        }
    }

    private func close() {
        if !model.isReadOnly {
            model.updateSettings { $0.generator = options }
        }
        dismiss()
    }
}
