import Foundation
import Network
import Observation
import VaultCore

/// Drives local-network sync and pairing for the UI (DESIGN.md §10). Nothing listens unless
/// the Sync sheet (or the pairing screen) is open.
@Observable
final class SyncCoordinator {
    enum Status: Equatable {
        case idle
        case waiting
        case working(String)
        case succeeded(String)
        case failed(String)
    }

    private(set) var status: Status = .idle
    /// Devices with the same vault (sync mode) or offering pairing (pairing mode).
    private(set) var peers: [SyncBrowser.Peer] = []
    /// Code to show while this device offers pairing.
    private(set) var pairingCode: String?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var listener: SyncListener?
    @ObservationIgnored private var browser: SyncBrowser?
    @ObservationIgnored private var pairingFailures = 0
    /// Distinguishes this app instance from peers with the same device name.
    @ObservationIgnored private let instanceID = UUID().uuidString.prefix(8).lowercased()

    static let maxPairingFailures = 3

    func attach(_ model: AppModel) { self.model = model }

    // MARK: - Sync between devices that hold the vault

    /// Starts advertising and browsing for devices with the same vault.
    func startSync() {
        guard let model, let vault = model.vault else { return }
        stop()
        let key = vault.syncKey
        let tag = SyncCrypto.advertisementTag(syncKey: key)
        do {
            listener = try SyncListener(
                psk: key,
                serviceName: DeviceInfo.name,
                txt: ["mode": "sync", "tag": tag, "id": String(instanceID)]
            ) { [weak self] connection in
                Task { @MainActor in await self?.handleIncomingSync(connection) }
            }
            Task {
                do { try await listener?.start() } catch { status = .failed(error.localizedDescription) }
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
        startBrowsing { $0["mode"] == "sync" && $0["tag"] == tag }
        status = .waiting
    }

    /// Syncs with a peer (this device initiates).
    func sync(with peer: SyncBrowser.Peer) async {
        guard let model, let vault = model.vault else { return }
        status = .working("Syncing with \(peer.name)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: vault.syncKey)
        defer { connection.close() }
        do {
            try await connection.open()
            let reply = try await SyncProtocol.initiateSync(on: connection, file: model.syncFile(), device: DeviceInfo.name)
            let outcome = try model.mergeFromPeer(file: reply.file)
            status = .succeeded(Self.summary(outcome, peer: peer.name))
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func handleIncomingSync(_ connection: SyncConnection) async {
        defer { connection.close() }
        do {
            try await connection.open()
            let box = PeerNameBox()
            try await SyncProtocol.respondToSync(on: connection, device: DeviceInfo.name) { [weak self] file, peer in
                try await MainActor.run {
                    guard let model = self?.model else { throw VaultError.io("The vault is locked.") }
                    box.outcome = try model.mergeFromPeer(file: file)
                    box.name = peer
                    return try model.syncFile()
                }
            }
            if let outcome = box.outcome {
                status = .succeeded(Self.summary(outcome, peer: box.name ?? "another device"))
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private static func summary(_ outcome: UnlockedVault.SyncOutcome, peer: String) -> String {
        var text = outcome.recordsChanged == 0
            ? "Up to date with \(peer)."
            : "Synced with \(peer): \(outcome.recordsChanged) item\(outcome.recordsChanged == 1 ? "" : "s") updated."
        if outcome.adoptedNewerPassword {
            text += " The master password was changed on another device; use the new one next time you unlock."
        }
        return text
    }

    // MARK: - Pairing a new device

    /// Existing device: offers the vault to a new device that enters the shown code.
    func startPairingOffer() {
        guard let model, model.vault != nil else { return }
        stop()
        let code = SyncCrypto.makePairingCode()
        pairingCode = code
        pairingFailures = 0
        do {
            listener = try SyncListener(
                psk: SyncCrypto.pairingKey(code: code),
                serviceName: DeviceInfo.name,
                txt: ["mode": "pair", "id": String(instanceID)]
            ) { [weak self] connection in
                Task { @MainActor in await self?.handlePairingRequest(connection) }
            }
            Task {
                do { try await listener?.start() } catch { status = .failed(error.localizedDescription) }
            }
            status = .waiting
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func handlePairingRequest(_ connection: SyncConnection) async {
        defer { connection.close() }
        guard let model, pairingCode != nil else { return }
        do {
            try await connection.open()
            let joiner = try await SyncProtocol.answerPairing(on: connection, device: DeviceInfo.name, file: model.syncFile())
            stop()  // single use
            status = .succeeded("Sent the vault to \(joiner ?? "the new device"). Unlock it there with your master password.")
        } catch {
            // Most likely a wrong code (TLS handshake failure). Limit guesses.
            pairingFailures += 1
            if pairingFailures >= Self.maxPairingFailures {
                stop()
                status = .failed("Pairing stopped after \(Self.maxPairingFailures) failed attempts. Start again to get a new code.")
            }
        }
    }

    /// New device: looks for devices offering pairing.
    func startLookingForPairingOffers() {
        stop()
        startBrowsing { $0["mode"] == "pair" }
        status = .waiting
    }

    /// New device: fetches the vault from `peer` using the code shown there.
    func join(_ peer: SyncBrowser.Peer, code: String) async {
        guard let model else { return }
        status = .working("Receiving the vault from \(peer.name)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: SyncCrypto.pairingKey(code: code))
        defer { connection.close() }
        do {
            try await connection.open(timeout: .seconds(10))
            let file = try await SyncProtocol.requestPairing(on: connection, device: DeviceInfo.name)
            stop()
            try model.replaceVault(with: file)
            status = .succeeded("Vault received. Unlock it with your master password.")
        } catch {
            status = .failed("Could not receive the vault. Check the code and try again.")
        }
    }

    // MARK: - Lifecycle

    func stop() {
        listener?.stop()
        listener = nil
        browser?.stop()
        browser = nil
        peers = []
        pairingCode = nil
        if case .waiting = status { status = .idle }
    }

    func reset() {
        stop()
        status = .idle
    }

    private func startBrowsing(filter: @escaping @Sendable ([String: String]) -> Bool) {
        let ownID = String(instanceID)
        browser = SyncBrowser { [weak self] found in
            let matching = found.filter { $0.txt["id"] != ownID && filter($0.txt) }
            Task { @MainActor in self?.peers = matching }
        }
        browser?.start()
    }
}

/// Carries results out of the responder's merge callback.
private final class PeerNameBox: @unchecked Sendable {
    var name: String?
    var outcome: UnlockedVault.SyncOutcome?
}
