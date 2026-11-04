import CryptoKit
import Foundation
import Network
import Observation
import VaultCore

/// Drives local-network sync and pairing for the UI (DESIGN.md §10). Nothing listens unless
/// the Sync sheet (or the pairing screen) is open, and everything stops when the vault locks.
@Observable
final class SyncCoordinator {
    enum Status: Equatable {
        case idle
        case working(String)
        case succeeded(String)
        case failed(String)

        var isWorking: Bool { if case .working = self { true } else { false } }
    }

    private(set) var status: Status = .idle
    /// Devices with the same vault (sync mode) or offering pairing (pairing mode).
    private(set) var peers: [SyncBrowser.Peer] = []
    /// Code to show while this device offers pairing.
    private(set) var pairingCode: String?

    /// How this device appears to others, e.g. "Mac · 3F9A".
    var ownDisplayName: String { SyncAdvertisement.displayName(instance: instanceID, kind: DeviceInfo.kind) }

    static let maxPairingFailures = 3
    static let pairingWindow: Duration = .seconds(180)
    /// Connections waiting to be handled while pairing; more are dropped, so idle connections
    /// can't block an honest joiner for the whole window.
    static let maxQueuedPairingConnections = 4

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var listener: SyncListener?
    @ObservationIgnored private var browser: SyncBrowser?
    @ObservationIgnored private var pairingFailures = 0
    /// Pairing connections are handled one after another, so every attempt is counted before
    /// the next one is tried. (They are queued, not dropped right away: Network.framework can
    /// open more than one connection for a single honest join.)
    @ObservationIgnored private var pairingQueue: Task<Void, Never>?
    @ObservationIgnored private var queuedPairingConnections = 0
    @ObservationIgnored private var pairingExpiry: Task<Void, Never>?
    /// Distinguishes this app instance from other devices (and from itself) on the network.
    @ObservationIgnored private let instanceID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()

    func attach(_ model: AppModel) { self.model = model }

    // MARK: - Sync between devices that hold the vault

    /// Advertises this device and browses for devices with the same vault.
    func startSync() {
        guard let key = model?.vault?.syncKey else { return }
        let advertisement = SyncAdvertisement.sync(syncKey: key, instance: instanceID, kind: DeviceInfo.kind)
        listen(psk: key, advertisement: advertisement) { [weak self] connection in
            await self?.handleIncomingSync(connection)
        }
        startBrowsing { $0.belongs(toVaultWith: key) }
    }

    /// Syncs with a peer (this device initiates).
    func sync(with peer: SyncBrowser.Peer) async {
        // Only the key is captured, not a copy of the vault, so nothing outlives a lock.
        guard let model, let key = model.vault?.syncKey else { return }
        status = .working("Syncing with \(peer.displayName)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: key)
        defer { connection.close() }
        do {
            try await connection.open()
            let reply = try await SyncProtocol.initiateSync(on: connection, file: model.sealedVault(), device: DeviceInfo.name)
            let changed = try model.mergeFromPeer(file: reply.file)
            status = .succeeded(Self.summary(changed: changed, peer: reply.device ?? peer.displayName))
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func handleIncomingSync(_ connection: SyncConnection) async {
        defer { connection.close() }
        let result = ResponderResult()
        do {
            try await connection.open()
            try await SyncProtocol.respondToSync(on: connection, device: DeviceInfo.name) { [weak self] file, peer in
                try await MainActor.run {
                    guard let model = self?.model else { throw AppError.locked }
                    result.changed = try model.mergeFromPeer(file: file)
                    result.peer = peer
                    return try model.sealedVault()
                }
            }
            if let changed = result.changed {
                status = .succeeded(Self.summary(changed: changed, peer: result.peer ?? "another device"))
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private static func summary(changed: Int, peer: String) -> String {
        changed == 0 ? "Up to date with \(peer)." : "Synced with \(peer): \(itemCount(changed)) updated."
    }

    // MARK: - Pairing a new device

    /// Existing device: offers the vault to a new device that enters the shown code, for a
    /// limited time, to one device, with a limited number of wrong attempts.
    func startPairingOffer() {
        guard model?.vault != nil else { return }
        let code = SyncCrypto.makePairingCode()
        guard let key = SyncCrypto.pairingKey(code: code) else { return }
        listen(psk: key, advertisement: .pairing(instance: instanceID, kind: DeviceInfo.kind)) { [weak self] connection in
            self?.enqueuePairingRequest(connection)
        }
        pairingCode = code
        pairingFailures = 0
        pairingExpiry = Task { [weak self] in
            try? await Task.sleep(for: Self.pairingWindow)
            guard !Task.isCancelled, let self, self.pairingCode == code else { return }
            self.stop()
            self.status = .failed("The pairing code expired. Start again to get a new one.")
        }
    }

    private func enqueuePairingRequest(_ connection: SyncConnection) {
        guard queuedPairingConnections < Self.maxQueuedPairingConnections else {
            connection.close()
            return
        }
        queuedPairingConnections += 1
        let previous = pairingQueue
        pairingQueue = Task { [weak self] in
            await previous?.value
            await self?.handlePairingRequest(connection)
            self?.queuedPairingConnections -= 1
        }
    }

    private func handlePairingRequest(_ connection: SyncConnection) async {
        defer { connection.close() }
        guard let model, pairingCode != nil else { return }  // stopped meanwhile
        do {
            try await connection.open(timeout: .seconds(5))
            let joiner = try await SyncProtocol.answerPairing(on: connection, device: DeviceInfo.name, file: model.sealedVault())
            stop()  // single use
            status = .succeeded("Sent the vault to \(joiner ?? "the new device"). Unlock it there with your master password.")
        } catch SyncError.handshakeFailed, SyncError.protocolViolation {
            // A wrong code (or a peer speaking nonsense). Closed or raced connections don't count.
            guard pairingCode != nil else { return }
            pairingFailures += 1
            if pairingFailures >= Self.maxPairingFailures {
                stop()
                status = .failed("Pairing stopped after \(Self.maxPairingFailures) failed attempts. Start again to get a new code.")
            }
        } catch {
            // Closed, timed out or cancelled: not a guess.
        }
    }

    /// New device: looks for devices offering pairing.
    func startLookingForPairingOffers() {
        reset()
        startBrowsing { $0.mode == .pair }
    }

    /// New device: fetches the vault from `peer` using the code shown there, and replaces the
    /// local vault with it. Returns true on success. Cancelling the calling task before the
    /// vault has arrived leaves everything unchanged.
    func join(_ peer: SyncBrowser.Peer, code: String) async -> Bool {
        guard let model else { return false }
        guard let key = SyncCrypto.pairingKey(code: code) else {
            status = .failed("Enter the full code shown on the other device.")
            return false
        }
        status = .working("Receiving the vault from \(peer.displayName)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: key)
        defer { connection.close() }
        let file: Data
        do {
            try await connection.open(timeout: .seconds(10))
            file = try await SyncProtocol.requestPairing(on: connection, device: DeviceInfo.name)
        } catch SyncError.handshakeFailed, SyncError.timedOut {
            status = .failed("Wrong code, or the other device stopped offering its vault.")
            return false
        } catch {
            status = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            return false
        }
        guard !Task.isCancelled else {
            status = .idle
            return false
        }
        do {
            stop()
            try model.replaceVault(with: file)
            status = .succeeded("Vault received. Unlock it with your master password.")
            return true
        } catch {
            status = .failed("Could not save the received vault: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Lifecycle

    /// Stops listening and browsing; keeps the last status visible.
    func stop() {
        pairingExpiry?.cancel()
        pairingExpiry = nil
        pairingQueue = nil
        listener?.stop()
        listener = nil
        browser?.stop()
        browser = nil
        peers = []
        pairingCode = nil
    }

    /// Stops everything and clears the status.
    func reset() {
        stop()
        status = .idle
    }

    /// Replaces any current listener with one for `psk`, and reports its failures — unless it
    /// has been replaced or stopped by then.
    private func listen(psk: SymmetricKey, advertisement: SyncAdvertisement,
                        onConnection: @escaping @MainActor @Sendable (SyncConnection) async -> Void) {
        reset()
        do {
            let created = try SyncListener(
                psk: psk,
                advertisement: advertisement,
                onFailure: { [weak self] error in
                    Task { @MainActor in self?.listenerFailed(error) }
                },
                onConnection: { connection in
                    Task { @MainActor in await onConnection(connection) }
                }
            )
            listener = created
            Task {
                do {
                    try await created.start()
                } catch {
                    if listener === created { listenerFailed(error) }
                }
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func listenerFailed(_ error: Error) {
        stop()
        status = .failed("Stopped listening for other devices: \(error.localizedDescription)")
    }

    private func startBrowsing(filter: @escaping @Sendable (SyncAdvertisement) -> Bool) {
        let ownID = instanceID
        browser = SyncBrowser(
            onChange: { [weak self] found in
                let matching = found.filter { $0.advertisement.instance != ownID && filter($0.advertisement) }
                Task { @MainActor in self?.peers = matching }
            },
            onFailure: { [weak self] error in
                Task { @MainActor in self?.status = .failed("Could not look for devices: \(error.localizedDescription)") }
            }
        )
        browser?.start()
    }
}

/// Carries results out of the responder's merge callback.
private final class ResponderResult: @unchecked Sendable {
    var peer: String?
    var changed: Int?
}
