import SwiftUI
import UniformTypeIdentifiers
import VaultCore

extension UTType {
    nonisolated static let hesperidesVault = UTType(exportedAs: "org.hesperides.vault", conformingTo: .data)
}

struct CreateVaultView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var confirmation = ""
    @State private var acknowledged = false
    @State private var working = false
    @State private var error: String?
    @State private var importing = false

    private var canCreate: Bool {
        !password.isEmpty && password == confirmation && acknowledged && !working
    }

    var body: some View {
        VStack(spacing: 24) {
            AppMark()
            Text("Create a vault. Everything is encrypted with your master password and stays on this device.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)

            VStack(alignment: .leading, spacing: 10) {
                SecureField("Master password", text: $password)
                    .textContentType(.newPassword)
                StrengthMeter(password: password)
                SecureField("Repeat master password", text: $confirmation)
                    .textContentType(.newPassword)
                    .onSubmit(create)
                if !confirmation.isEmpty && password != confirmation {
                    Text("Passwords don't match.").font(.caption).foregroundStyle(.red)
                }
                Toggle(isOn: $acknowledged) {
                    Text("I understand that if I forget the master password, my data **cannot be recovered**.")
                        .font(.callout)
                }
                .padding(.top, 4)
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 340)

            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            VStack(spacing: 10) {
                Button(action: create) {
                    if working { ProgressView().controlSize(.small) } else { Text("Create Vault") }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)

                Button("Open Existing Vault File…") { importing = true }
                    .buttonStyle(.link)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.hesperidesVault, .data]) { result in
            do {
                let url = try result.get()
                let data = try readSecurityScoped(url)
                try model.replaceVault(with: data)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func create() {
        guard canCreate else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.createVault(password: password)
                password = ""
                confirmation = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct UnlockView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var showBackups = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            AppMark()
            VStack(spacing: 12) {
                SecureField("Master password", text: $password)
                    .textContentType(.password)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(unlock)
                    .disabled(working)
                    .frame(maxWidth: 300)
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                Button(action: unlock) {
                    if working { ProgressView().controlSize(.small) } else { Text("Unlock") }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || working)
            }
            Button("Restore from Backup…") { showBackups = true }
                .buttonStyle(.link)
                .font(.callout)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
        .sheet(isPresented: $showBackups) { BackupsView() }
    }

    private func unlock() {
        guard !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.unlock(password: password)
                password = ""
            } catch {
                self.error = (error as? VaultError)?.errorDescription ?? error.localizedDescription
                password = ""
                focused = true
            }
        }
    }
}

struct BackupsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection: VaultRepository.Backup?
    @State private var confirming = false

    var body: some View {
        let backups = model.repository.listBackups()
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore from Backup").font(.title2.weight(.semibold))
            Text("Backups are encrypted copies made automatically on every save. Restoring replaces the current vault (which is itself backed up first). Backups open with your current master password.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if backups.isEmpty {
                ContentUnavailableView("No Backups Yet", systemImage: "clock.arrow.circlepath")
                    .frame(minHeight: 160)
            } else {
                List(backups, selection: $selection) { backup in
                    Text(backup.date.formatted(date: .abbreviated, time: .standard))
                        .tag(backup)
                }
                .frame(minHeight: 200)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore") { confirming = true }
                    .disabled(selection == nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .confirmationDialog("Replace the current vault with this backup?", isPresented: $confirming) {
            Button("Restore", role: .destructive) {
                guard let selection else { return }
                do {
                    try model.restore(selection)
                    dismiss()
                } catch {
                    model.alertMessage = error.localizedDescription
                }
            }
        }
    }
}

func readSecurityScoped(_ url: URL) throws -> Data {
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    return try Data(contentsOf: url)
}
