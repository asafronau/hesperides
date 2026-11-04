import SwiftUI
import UniformTypeIdentifiers
import VaultCore

/// macOS: the Settings window (tabs). iOS: a sheet with one form.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        Group {
            if model.phase == .unlocked {
                TabView {
                    Tab("General", systemImage: "gearshape") { Form { GeneralSection() }.formStyle(.grouped) }
                    Tab("Security", systemImage: "lock") { Form { SecuritySection() }.formStyle(.grouped) }
                    Tab("Backup", systemImage: "externaldrive") { Form { BackupSection() }.formStyle(.grouped) }
                }
            } else {
                ContentUnavailableView("Vault Locked", systemImage: "lock", description: Text("Unlock the vault to change settings."))
            }
        }
        .frame(width: 500, height: 360)
        #else
        NavigationStack {
            Form {
                GeneralSection()
                SecuritySection()
                BackupSection()
                ICloudBackupNote()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #endif
    }
}

private struct GeneralSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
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
        } header: {
            Text("General")
        } footer: {
            #if os(macOS)
            Text("The vault also locks when your Mac sleeps or its screen locks.")
            #else
            Text("The timer keeps running while the app is in the background.")
            #endif
        }
        .disabled(model.isReadOnly)
    }
}

private struct SecuritySection: View {
    @Environment(AppModel.self) private var model
    @State private var showChange = false

    var body: some View {
        Section {
            LabeledContent("Master password") {
                Button("Change…") { showChange = true }
                    .disabled(model.isReadOnly)
            }
            if let vault = model.vault {
                LabeledContent("Key derivation", value: "Argon2id, \(vault.header.kdf.memoryKiB / 1024) MiB, \(vault.header.kdf.iterations) passes")
                LabeledContent("Encryption", value: "AES-256-GCM")
            }
        } header: {
            Text("Security")
        } footer: {
            Text("Changing the master password also changes the encryption key and re-encrypts the automatic backups, so old copies cannot read anything new. Sync first: afterwards, add your other devices again (Sync → Add a Device). Copies you exported earlier keep their old password.")
        }
        .sheet(isPresented: $showChange) { ChangePasswordView() }
    }
}

private struct BackupSection: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var exportDocument: VaultDocument?
    @State private var importing = false
    @State private var pendingImport: Data?
    @State private var showBackups = false
    @State private var backupCount = 0

    var body: some View {
        Section {
            LabeledContent("Encrypted copy") {
                Button("Export…") {
                    do {
                        exportDocument = VaultDocument(data: try model.sealedVault())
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
            LabeledContent("Automatic backups (\(backupCount))") {
                Button("Restore…") { showBackups = true }
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("Exports are encrypted with your current master password. Use them to move the vault to another device, e.g. with AirDrop. Restoring a backup locks the vault.")
        }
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
        .onAppear { backupCount = model.repository.listBackups().count }
    }
}

#if os(iOS)
private struct ICloudBackupNote: View {
    var body: some View {
        Section("iCloud") {
            Text("Hesperides never uses iCloud. To keep even the encrypted vault out of iCloud Backup, open Settings → your name → iCloud → iCloud Backup and turn off Hesperides. Quick Start transfers to a new iPhone and encrypted computer backups still include it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
#endif

struct ChangePasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    private var canChange: Bool { !current.isEmpty && !new.isEmpty && new == confirmation }

    var body: some View {
        Form {
            Section {
                SecureField("Current master password", text: $current)
            }
            Section {
                SecureField("New master password", text: $new)
                StrengthMeter(password: new)
                SecureField("Repeat new master password", text: $confirmation)
                    .onSubmit(change)
            } footer: {
                if !confirmation.isEmpty && new != confirmation {
                    Text("New passwords don't match.").foregroundStyle(.red)
                } else if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Change Master Password", onCancel: { dismiss() },
                     confirmTitle: "Change", canConfirm: canChange, working: working, onConfirm: change)
        .macSheetSize(width: 400)
        .disabled(working)
    }

    private func change() {
        guard canChange, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.changePassword(current: current, new: new)
                model.showToast("Master password changed. Add your other devices again to keep syncing.")
                dismiss()
            } catch VaultError.wrongPasswordOrCorrupted {
                error = "The current master password is incorrect."
            } catch {
                self.error = error.localizedDescription
            }
        }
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
        Form {
            Section {
                SecureField("Master password of the imported file", text: $password)
                    .onSubmit(importFile)
            } footer: {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Items are merged into this vault. For items in both, the most recently changed version wins.")
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Import and Merge", onCancel: { dismiss() },
                     confirmTitle: "Import", canConfirm: !password.isEmpty, working: working, onConfirm: importFile)
        .macSheetSize(width: 420)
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
                self.error = error.localizedDescription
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
