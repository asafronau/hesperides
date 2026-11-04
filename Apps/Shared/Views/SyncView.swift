import SwiftUI
import VaultCore

/// Sync with your other devices on the same network, or add a new device.
struct SyncView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .sync
    @State private var appeared = false

    enum Mode: Hashable { case sync, addDevice }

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
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Looking for your devices…").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(sync.peers) { peer in
                        Button {
                            Task { await sync.sync(with: peer) }
                        } label: {
                            Label(peer.name, systemImage: "laptopcomputer.and.iphone")
                        }
                        .disabled(isWorking)
                    }
                } header: {
                    Text("Devices with this vault")
                } footer: {
                    Text("Open Sync on the other device too. Only devices that hold this same vault can connect; everything stays on your local network and is encrypted.")
                }
            case .addDevice:
                Section {
                    if let code = sync.pairingCode {
                        VStack(spacing: 8) {
                            Text(code.prefix(3) + " " + code.suffix(3))
                                .font(.system(size: 40, weight: .semibold, design: .monospaced))
                                .textSelection(.enabled)
                                .accessibilityLabel("Pairing code \(code.map(String.init).joined(separator: " "))")
                            Text("On the new device, choose “Set Up from Another Device” and enter this code.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                } footer: {
                    Text("The new device receives the encrypted vault and still needs your master password to open it. The code works once.")
                }
            }

            if let message = statusMessage {
                Section {
                    Label(message.text, systemImage: message.icon)
                        .foregroundStyle(message.color)
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Sync", cancelTitle: "Done", onCancel: { dismiss() })
        .macSheetWidth(440)
        #if os(macOS)
        .frame(minHeight: 360)
        #endif
        .onAppear {
            mode = model.syncSheetMode
            appeared = true
            start(mode)
        }
        .onChange(of: mode) { _, newMode in if appeared { start(newMode) } }
        .onDisappear { sync.reset() }
    }

    private var isWorking: Bool {
        if case .working = model.sync.status { return true }
        return false
    }

    private func start(_ mode: Mode) {
        switch mode {
        case .sync: model.sync.startSync()
        case .addDevice: model.sync.startPairingOffer()
        }
    }

    private var statusMessage: (text: String, icon: String, color: Color)? {
        switch model.sync.status {
        case .idle, .waiting: nil
        case .working(let text): (text, "arrow.triangle.2.circlepath", .secondary)
        case .succeeded(let text): (text, "checkmark.circle.fill", .green)
        case .failed(let text): (text, "exclamationmark.triangle.fill", .orange)
        }
    }
}

/// New device: receive the vault from a device that is offering pairing.
struct JoinVaultView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SyncBrowser.Peer?
    @State private var code = ""

    var body: some View {
        let sync = model.sync
        Form {
            Section {
                if sync.peers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking for devices…").foregroundStyle(.secondary)
                    }
                }
                ForEach(sync.peers) { peer in
                    Button {
                        selected = peer
                    } label: {
                        HStack {
                            Label(peer.name, systemImage: "laptopcomputer.and.iphone")
                            Spacer()
                            if selected == peer { Image(systemName: "checkmark") }
                        }
                    }
                }
            } header: {
                Text("Devices offering a vault")
            } footer: {
                Text("On the device that has your vault, open Sync → Add a Device.")
            }

            Section("Pairing code") {
                TextField("6-digit code", text: $code)
                    .font(.title3.monospaced())
                    .plainEntry()
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .onChange(of: code) { _, new in code = String(new.filter(\.isNumber).prefix(6)) }
            }

            if case .failed(let message) = sync.status {
                Section { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            } else if case .working(let message) = sync.status {
                Section { Label(message, systemImage: "arrow.down.circle") }
            }
        }
        .formStyle(.grouped)
        .sheetChrome("Set Up from Another Device", onCancel: { dismiss() },
                     confirmTitle: "Receive", canConfirm: selected != nil && code.count == 6,
                     working: isWorking) {
            guard let selected else { return }
            Task {
                await sync.join(selected, code: code)
                if case .succeeded = sync.status { dismiss() }
            }
        }
        .macSheetWidth(440)
        #if os(macOS)
        .frame(minHeight: 360)
        #endif
        .onAppear { sync.startLookingForPairingOffers() }
        .onDisappear { if model.phase == .needsSetup { sync.reset() } }
    }

    private var isWorking: Bool {
        if case .working = model.sync.status { return true }
        return false
    }
}
