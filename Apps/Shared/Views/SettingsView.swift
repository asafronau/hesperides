import SwiftUI
import UniformTypeIdentifiers
import VaultCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.phase == .unlocked {
                TabView {
                    Tab("General", systemImage: "gearshape") { GeneralSettings() }
                    Tab("Security", systemImage: "lock") { SecuritySettings() }
                    Tab("Backup", systemImage: "externaldrive") { BackupSettings() }
                }
            } else {
                ContentUnavailableView("Vault Locked", systemImage: "lock", description: Text("Unlock the vault to change settings."))
            }
        }
        .frame(width: 500, height: 340)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Picker("Lock after inactivity", selection: Binding(
                get: { model.settings.autoLockSeconds },
                set: { value in model.updateSettings { $0.autoLockSeconds = value } }
            )) {
                ForEach(VaultSettings.autoLockChoices, id: \.self) { seconds in
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide))).tag(seconds)
                }
            }
            Picker("Clear copied values after", selection: Binding(
                get: { model.settings.clipboardClearSeconds },
                set: { value in model.updateSettings { $0.clipboardClearSeconds = value } }
            )) {
                ForEach(VaultSettings.clipboardClearChoices, id: \.self) { seconds in
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide))).tag(seconds)
                }
            }
            Text("The vault also locks when your Mac sleeps or its screen locks.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .disabled(model.isReadOnly)
    }
}

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @State private var showChange = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Master password") {
                    Button("Change…") { showChange = true }
                        .disabled(model.isReadOnly)
                }
            } footer: {
                Text("Changing the master password also re-encrypts the automatic backups. Copies you exported earlier keep the password they were exported with.")
            }
            Section {
                if let vault = model.vault {
                    LabeledContent("Key derivation", value: "Argon2id, \(vault.header.kdf.memoryKiB / 1024) MiB, \(vault.header.kdf.iterations) passes")
                    LabeledContent("Encryption", value: "AES-256-GCM")
                    LabeledContent("Vault ID", value: String(vault.vaultID.uuidString.prefix(8)))
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showChange) { ChangePasswordView() }
    }
}

struct ChangePasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    private var canChange: Bool { !current.isEmpty && !new.isEmpty && new == confirmation && !working }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Change Master Password").font(.title2.weight(.semibold))
            SecureField("Current master password", text: $current)
                .textContentType(.password)
            SecureField("New master password", text: $new)
                .textContentType(.newPassword)
            StrengthMeter(password: new)
            SecureField("Repeat new master password", text: $confirmation)
                .textContentType(.newPassword)
                .onSubmit(change)
            if !confirmation.isEmpty && new != confirmation {
                Text("New passwords don't match.").font(.caption).foregroundStyle(.red)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: change) {
                    if working { ProgressView().controlSize(.small) } else { Text("Change Password") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canChange)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }

    private func change() {
        guard canChange else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.changePassword(current: current, new: new)
                model.showToast("Master password changed.")
                dismiss()
            } catch VaultError.wrongPasswordOrCorrupted {
                error = "The current master password is incorrect."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct BackupSettings: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var exportDocument: VaultDocument?
    @State private var importing = false
    @State private var pendingImport: Data?
    @State private var showBackups = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Encrypted copy") {
                    Button("Export…") {
                        do {
                            exportDocument = VaultDocument(data: try model.exportData())
                            exporting = true
                        } catch {
                            model.alertMessage = error.localizedDescription
                        }
                    }
                }
                LabeledContent("Merge another vault file") {
                    Button("Import…") { importing = true }
                        .disabled(model.isReadOnly)
                }
            } footer: {
                Text("Exports are encrypted with your current master password. Use them to move the vault to another device, e.g. with AirDrop.")
            }
            Section {
                LabeledContent("Automatic backups") {
                    Button("Restore…") { showBackups = true }
                }
            } footer: {
                Text("\(model.repository.listBackups().count) encrypted backups stored on this Mac. Restoring locks the vault.")
            }
        }
        .formStyle(.grouped)
        .fileExporter(
            isPresented: $exporting,
            document: exportDocument,
            contentType: .hesperidesVault,
            defaultFilename: "Hesperides \(Date().formatted(.iso8601.year().month().day())).hesp"
        ) { result in
            if case .failure(let error) = result { model.alertMessage = error.localizedDescription }
            exportDocument = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.hesperidesVault, .data]) { result in
            do {
                pendingImport = try readSecurityScoped(result.get())
            } catch {
                model.alertMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } })) {
            if let data = pendingImport { ImportPasswordView(file: data) }
        }
        .sheet(isPresented: $showBackups) { BackupsView() }
    }
}

private struct ImportPasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let file: Data
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import and Merge").font(.title2.weight(.semibold))
            Text("Enter the master password of the file you are importing. Its items are merged into this vault; for items in both, the most recently changed version wins.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Master password of the imported file", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(importFile)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: importFile) {
                    if working { ProgressView().controlSize(.small) } else { Text("Import") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func importFile() {
        guard !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let changed = try await model.importAndMerge(file: file, password: password)
                model.showToast("Imported \(changed) item\(changed == 1 ? "" : "s").")
                dismiss()
            } catch {
                self.error = (error as? VaultError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

nonisolated struct VaultDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.hesperidesVault]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
