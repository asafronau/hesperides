import SwiftUI
import VaultCore

/// Password generator (DESIGN.md §7). Options are saved to the vault when the sheet goes away
/// (any way: buttons, Escape, or swiping it down on iOS).
struct GeneratorSheet: View {
    enum Mode {
        case standalone
        case pick((String) -> Void)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    @State private var options: GeneratorOptions
    @State private var password = ""
    @State private var error: String?

    init(mode: Mode, options: GeneratorOptions) {
        self.mode = mode
        _options = State(initialValue: options)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Text(password.isEmpty ? " " : password)
                        .font(.system(.title3, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("Generated password")
                        .accessibilityValue(password)
                    Button(action: regenerate) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Generate another")
                    .accessibilityLabel("Generate another")
                    .keyboardShortcut("r", modifiers: .command)
                }
            } footer: {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(String(format: "About %.0f bits of entropy", PasswordGenerator.entropyBits(for: options)))
                }
            }

            Section {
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
                Toggle("Letters (a–z, A–Z)", isOn: $options.letters)
                Toggle("Numbers (0–9)", isOn: $options.digits)
                Toggle("Special characters", isOn: $options.special)
                if options.special {
                    HStack {
                        TextField("Allowed special characters", text: $options.specialAllowlist)
                            .font(.body.monospaced())
                            .plainEntry()
                        Button("Reset") { options.specialAllowlist = GeneratorOptions.defaultSpecialAllowlist }
                            .buttonStyle(.borderless)
                            .disabled(options.specialAllowlist == GeneratorOptions.defaultSpecialAllowlist)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .modifier(GeneratorChrome(mode: mode, password: password, onClose: close, copy: {
            model.copy(password, label: "Password")
        }))
        .macSheetSize(width: 440)
        .onAppear(perform: regenerate)
        .onChange(of: options) { regenerate() }
        .onDisappear(perform: persistOptions)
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

    private func persistOptions() {
        if !model.isReadOnly { model.updateSettings { $0.generator = options } }
    }

    private func close() { dismiss() }
}

private struct GeneratorChrome: ViewModifier {
    let mode: GeneratorSheet.Mode
    let password: String
    let onClose: () -> Void
    let copy: () -> Void

    func body(content: Content) -> some View {
        switch mode {
        case .standalone:
            content.sheetChrome("Password Generator", cancelTitle: "Done", onCancel: onClose,
                                confirmTitle: "Copy", canConfirm: !password.isEmpty) {
                copy()
                onClose()
            }
        case .pick(let use):
            content.sheetChrome("Password Generator", onCancel: onClose,
                                confirmTitle: "Use Password", canConfirm: !password.isEmpty) {
                use(password)
                onClose()
            }
        }
    }
}
