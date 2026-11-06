import AppCore
import SwiftUI
import VaultCore

/// Sync with your other devices on the same network, or add a new device.
struct SyncView: View {
    typealias Mode = AppModel.SyncSheetMode

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode

    init(initialMode: Mode) {
        _mode = State(initialValue: initialMode)
    }

    var body: some View {
        let sync = model.sync
        Form {
            Section {
                Picker("Mode", selection: $mode) {
                    Text("Sync").tag(Mode.sync)
                    Text("Add a Device").tag(Mode.addDevice)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            switch mode {
            case .sync:
                Section {
                    if sync.peers.isEmpty {
                        SearchingRow(text: "Looking for your devices…")
                    }
                    ForEach(sync.peers) { peer in
                        Button {
                            Task { await sync.sync(with: peer) }
                        } label: {
                            Label(peer.displayName, systemImage: "laptopcomputer.and.iphone")
                        }
                        .disabled(sync.status.isWorking)
                    }
                } header: {
                    Text("Devices with this vault")
                } footer: {
                    Text("Open Sync on the other device too. This device appears there as “\(sync.ownDisplayName)”. Only devices that hold this same vault appear, and only on your local network. A vault created on another device never syncs with this one, even with the same master password: add that device with Add a Device instead. The same applies after a master password change.")
                }
            case .addDevice:
                Section {
                    if let code = sync.pairingCode {
                        VStack(spacing: 8) {
                            Text(code)
                                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                                .minimumScaleFactor(0.5)
                                .lineLimit(1)
                                .accessibilityLabel("Pairing code")
                                .accessibilityValue(code.map(String.init).joined(separator: " "))
                            Text("On the other device, choose “Set Up from Another Device”. If it already has a vault, lock it and choose “Replace with Vault from Another Device” instead. Then pick “\(sync.ownDisplayName)” and enter this code.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                } footer: {
                    Text("The new device receives the encrypted vault and still needs your master password to open it. The code works once and expires in \(SyncCoordinator.pairingWindow.formatted(.units(allowed: [.minutes], width: .wide))).")
                }
            }

            if let message = SyncStatusMessage(sync.status) {
                Section { message }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Sync", cancelTitle: "Done", onCancel: { dismiss() })
        .macSheetSize(width: 480, minHeight: 380)
        .onChange(of: mode, initial: true) { _, mode in
            switch mode {
            case .sync: sync.startSync()
            case .addDevice: sync.startPairingOffer()
            }
        }
        .onDisappear { sync.reset() }
    }
}

/// New device: receive the vault from a device that is offering pairing.
struct JoinVaultView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SyncBrowser.Peer?
    @State private var code = ""
    @State private var joinTask: Task<Void, Never>?

    @State private var confirmReplace = false

    private func receive() {
        guard let selected, joinTask == nil else { return }
        joinTask = Task {
            if await model.sync.join(selected, code: code) { dismiss() }
            joinTask = nil
        }
    }

    var body: some View {
        let sync = model.sync
        Form {
            Section {
                if sync.peers.isEmpty {
                    SearchingRow(text: "Looking for devices…")
                }
                ForEach(sync.peers) { peer in
                    Button {
                        selected = peer
                    } label: {
                        HStack {
                            Label(peer.displayName, systemImage: "laptopcomputer.and.iphone")
                            Spacer()
                            if selected == peer { Image(systemName: "checkmark") }
                        }
                    }
                }
            } header: {
                Text("Devices offering a vault")
            } footer: {
                Text("On the device that has your vault, open Sync → Add a Device. Pick the device whose name matches the one shown there. Your current vault on this device, if any, is replaced (it stays in its backups).")
            }

            Section("Pairing code") {
                TextField("XXXX-XXXX-XXXX", text: $code)
                    .font(.title3.monospaced())
                    .codeEntry()
            }

            if let message = SyncStatusMessage(sync.status) {
                Section { message }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Set Up from Another Device", onCancel: { joinTask?.cancel(); dismiss() },
                     confirmTitle: "Receive",
                     canConfirm: selected != nil && SyncCrypto.normalizePairingCode(code) != nil,
                     working: sync.status.isWorking, cancelStopsWork: true) {
            // Replacing an existing vault needs a confirmation: anyone holding the device could
            // otherwise swap it without the master password.
            if model.phase == .needsSetup { receive() } else { confirmReplace = true }
        }
        .confirmationDialog("Replace the vault on this device?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace Vault", role: .destructive, action: receive)
        } message: {
            Text("The vault on this device is replaced by the one from the other device. The current vault is kept as a backup.")
        }
        .macSheetSize(width: 480, minHeight: 380)
        .onAppear { sync.startLookingForPairingOffers() }
        .onDisappear {
            joinTask?.cancel()  // a vault that arrives after Cancel is not installed
            sync.reset()
        }
    }
}

private struct SearchingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

/// The coordinator's status as a row, or nil when there is nothing to show.
private struct SyncStatusMessage: View {
    let text: String
    let icon: String
    let color: Color

    init?(_ status: SyncCoordinator.Status) {
        switch status {
        case .idle: return nil
        case .working(let text): (self.text, icon, color) = (text, "arrow.triangle.2.circlepath", .secondary)
        case .succeeded(let text): (self.text, icon, color) = (text, "checkmark.circle.fill", .green)
        case .failed(let text): (self.text, icon, color) = (text, "exclamationmark.triangle.fill", .orange)
        }
    }

    var body: some View {
        Label(text, systemImage: icon).foregroundStyle(color)
    }
}
