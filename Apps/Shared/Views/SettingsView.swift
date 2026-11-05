import AppCore
import SwiftUI
import UniformTypeIdentifiers
import VaultCore

/// macOS: the Settings window (tabs). iOS: a sheet with one form.
/// Sheets opened from the settings sections. `SettingsView` presents them from the form
/// itself: sheets attached inside a Form section are unreliable on iOS (their contents can be
/// missing from the accessibility tree, so VoiceOver can't reach them).
@Observable
final class SettingsSheets {
    var changePassword = false
    var pendingImport: Data?
    var backups = false
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sheets = SettingsSheets()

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
        .modifier(SettingsSheetsPresenter(sheets: sheets))
        #else
        NavigationStack {
            Form {
                GeneralSection()
                SecuritySection()
                BackupSection()
                ICloudBackupNote()
            }
            .modifier(SettingsSheetsPresenter(sheets: sheets))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .appAlert(model)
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
    @Environment(SettingsSheets.self) private var sheets

    var body: some View {
        Section {
            LabeledContent("Master password") {
                Button("Change…") { sheets.changePassword = true }
                    .disabled(model.isReadOnly)
                    .accessibilityIdentifier(AccessibilityID.settingsChangePassword)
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
    }
}

private struct SettingsSheetsPresenter: ViewModifier {
    @Bindable var sheets: SettingsSheets

    func body(content: Content) -> some View {
        content
            .environment(sheets)
            .sheet(isPresented: $sheets.changePassword) { ChangePasswordView() }
            .sheet(isPresented: Binding(get: { sheets.pendingImport != nil }, set: { if !$0 { sheets.pendingImport = nil } })) {
                if let data = sheets.pendingImport { ImportPasswordView(file: data) }
            }
            .sheet(isPresented: $sheets.backups) { BackupsView() }
    }
}

private struct BackupSection: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsSheets.self) private var sheets
    @State private var exporting = false
    @State private var exportDocument: VaultDocument?
    @State private var importing = false
    @State private var backupCount = 0
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent("Encrypted copy") {
                Button("Export…") {
                    do {
                        exportDocument = VaultDocument(data: try model.sealedVault())
                        exporting = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            LabeledContent("Merge another vault file") {
                Button("Import…") { importing = true }
                    .disabled(model.isReadOnly)
            }
            LabeledContent("Automatic backups (\(backupCount))") {
                Button("Restore…") { sheets.backups = true }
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
            if case .failure(let failure) = result { error = failure.localizedDescription }
            exportDocument = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.hesperidesVault, .data]) { result in
            do {
                sheets.pendingImport = try readSecurityScoped(result.get())
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onAppear { backupCount = model.repository.listBackups().count }
        .errorAlert($error)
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
    @State private var action = AsyncAction()

    private var canChange: Bool { !current.isEmpty && NewPasswordFields.isComplete(new, confirmation) }

    var body: some View {
        Form {
            Section {
                SecureField("Current master password", text: $current)
                    .masterPasswordEntry()
                    .accessibilityIdentifier(AccessibilityID.changeCurrent)
            }
            Section {
                NewPasswordFields(label: "New master password", password: $new, confirmation: $confirmation, onSubmit: change,
                                  identifiers: (AccessibilityID.changeNew, AccessibilityID.changeConfirmation))
            } footer: {
                if let error = action.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Sync your other devices first: afterwards they need to be added again.")
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Change Master Password", onCancel: { dismiss() },
                     confirmTitle: "Change", canConfirm: canChange, working: action.isRunning, onConfirm: change)
        .interactiveDismissDisabled(action.isRunning)
        .macSheetSize(width: 480)
        .disabled(action.isRunning)
    }

    private func change() {
        guard canChange else { return }
        action.run {
            do {
                try await model.changePassword(current: current, new: new)
            } catch VaultError.wrongPasswordOrCorrupted {
                throw ChangePasswordError.wrongCurrentPassword
            }
            model.showToast("Master password changed. Add your other devices again to keep syncing.")
            dismiss()
        }
    }

    private enum ChangePasswordError: LocalizedError {
        case wrongCurrentPassword
        var errorDescription: String? { "The current master password is incorrect." }
    }
}

private struct ImportPasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let file: Data
    @State private var password = ""
    @State private var action = AsyncAction()

    var body: some View {
        Form {
            Section {
                SecureField("Master password of the imported file", text: $password)
                    .masterPasswordEntry()
                    .onSubmit(importFile)
            } footer: {
                if let error = action.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Items are merged into this vault. For items in both, the most recently changed version wins.")
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Import and Merge", onCancel: { dismiss() },
                     confirmTitle: "Import", canConfirm: !password.isEmpty, working: action.isRunning, onConfirm: importFile)
        .interactiveDismissDisabled(action.isRunning)
        .macSheetSize(width: 480)
    }

    private func importFile() {
        guard !password.isEmpty else { return }
        action.run {
            let changed = try await model.importAndMerge(file: file, password: password)
            model.showToast("Imported \(itemCount(changed)).")
            dismiss()
        }
    }
}
