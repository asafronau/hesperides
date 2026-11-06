import AppCore
import SwiftUI
import VaultCore

struct CreateVaultView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var confirmation = ""
    @State private var acknowledged = false
    @State private var action = AsyncAction()
    @State private var importing = false
    @State private var joining = false

    private var canCreate: Bool {
        NewPasswordFields.isComplete(password, confirmation) && acknowledged && !action.isRunning
    }

    var body: some View {
        VStack(spacing: 24) {
            AppMark()
            VStack(spacing: 8) {
                Text("Create a vault. Everything is encrypted with your master password and stays on this device.")
                Text("Already use Hesperides on another device? Choose **Set Up from Another Device** below instead. A new vault never syncs with an existing one, even with the same master password.")
                    .font(.callout)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 380)

            VStack(alignment: .leading, spacing: 10) {
                NewPasswordFields(label: "Master password", password: $password, confirmation: $confirmation, onSubmit: create)
                Toggle(isOn: $acknowledged) {
                    Text("I understand that if I forget the master password, my data **cannot be recovered**.")
                        .font(.callout)
                }
                .accessibilityIdentifier(AccessibilityID.createAcknowledge)
                .padding(.top, 4)
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 340)

            if let error = action.error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            VStack(spacing: 10) {
                Button(action: create) {
                    if action.isRunning { ProgressView().controlSize(.small) } else { Text("Create Vault") }
                }
                .accessibilityIdentifier(AccessibilityID.createSubmit)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)

                Group {
                    Button("Set Up from Another Device…") { joining = true }
                    Button("Open Existing Vault File…") { importing = true }
                }
                .linkButtonStyle()
                .disabled(action.isRunning)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $joining) { JoinVaultView() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.hesperidesVault, .data]) { result in
            action.run { try model.replaceVault(with: readSecurityScoped(result.get())) }
        }
    }

    private func create() {
        guard canCreate else { return }
        action.run {
            try await model.createVault(password: password)
            password = ""
            confirmation = ""
        }
    }
}

struct UnlockView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var action = AsyncAction()
    @State private var showBackups = false
    @State private var joining = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            AppMark()
            VStack(spacing: 12) {
                SecureField("Master password", text: $password)
                    .masterPasswordEntry()
                    .accessibilityIdentifier(AccessibilityID.unlockPassword)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(unlock)
                    .disabled(action.isRunning)
                    .frame(maxWidth: 300)
                if let error = action.error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                Button(action: unlock) {
                    if action.isRunning { ProgressView().controlSize(.small) } else { Text("Unlock") }
                }
                .accessibilityIdentifier(AccessibilityID.unlockSubmit)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || action.isRunning)
            }
            VStack(spacing: 8) {
                Button("Restore from Backup…") { showBackups = true }
                Button("Replace with Vault from Another Device…") { joining = true }
            }
            .linkButtonStyle()
            .font(.callout)
            .disabled(action.isRunning)  // don't swap the file while it is being unlocked
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
        .sheet(isPresented: $showBackups) { BackupsView() }
        .sheet(isPresented: $joining) { JoinVaultView() }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        let attempt = password
        password = ""
        action.run {
            defer { focused = true }
            try await model.unlock(password: attempt)
        }
    }
}
