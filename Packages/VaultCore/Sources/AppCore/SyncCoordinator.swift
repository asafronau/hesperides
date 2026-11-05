import CryptoKit
import Foundation
import Network
import Observation
import VaultCore

/// Drives local-network sync and pairing for the UI (DESIGN.md §10). Nothing listens unless
/// the Sync sheet (or the pairing screen) is open, and everything stops when the vault locks.
///
/// Every start (sync, pairing offer, looking for offers) begins a new *session*; stopping
/// ends it. Connections, callbacks and results that belong to an ended session are closed
/// or ignored, so an old pairing code or a stopped listener can never act on a new session.
@Observable
public final class SyncCoordinator {
    public enum Status: Equatable, Sendable {
        case idle
        case working(String)
        case succeeded(String)
        case failed(String)

        public var isWorking: Bool { if case .working = self { true } else { false } }
    }

    public private(set) var status: Status = .idle
    /// Devices with the same vault (sync mode) or offering pairing (pairing mode).
    public private(set) var peers: [SyncBrowser.Peer] = []
    /// Code to show while this device offers pairing.
    public private(set) var pairingCode: String?
    /// Wrong codes entered on other devices during the current pairing offer.
    public private(set) var pairingFailures = 0

    /// How this device appears to others in the current session, e.g. "Mac · 3F9A".
    public var ownDisplayName: String { SyncAdvertisement.displayName(instance: instanceID, kind: device.kind) }

    /// Wrong codes after which a pairing offer stops. With 60-bit codes guessing is hopeless
    /// anyway; the limit protects a code that was partly seen over someone's shoulder.
    public static let maxPairingFailures = 5
    public static let pairingWindow: Duration = .seconds(180)
    /// Incoming connections handled at once before they authenticate; more are refused, so
    /// a flood from the network can't exhaust the device.
    public static let maxPendingConnections = 4
    /// How long an incoming connection may take to complete the TLS handshake.
    static let handshakeTimeout: Duration = .seconds(5)
    /// Records dated further ahead than this get a "check the clock" note after a sync.
    static let clockSkewTolerance: TimeInterval = 24 * 3600

    @ObservationIgnored private let network: any SyncNetwork
    @ObservationIgnored private let device: DeviceIdentity
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var listener: (any SyncListening)?
    @ObservationIgnored private var browser: (any SyncBrowsing)?
    @ObservationIgnored private var pairingExpiry: Task<Void, Never>?
    /// Incremented by every stop; work captured under an older value is ignored.
    @ObservationIgnored private var session = 0
    /// Connections in progress, closed when the session ends.
    @ObservationIgnored private var connections: [ObjectIdentifier: SyncConnection] = [:]
    @ObservationIgnored private var pendingIncoming = 0
    /// Set once a joiner has authenticated: a pairing offer is single use.
    @ObservationIgnored private var pairingClaimed = false
    /// Distinguishes this device from others (and from itself) on the network. New for every
    /// session, so the device can't be followed from one session to the next.
    @ObservationIgnored private var instanceID = SyncAdvertisement.makeInstanceID()

    init(network: any SyncNetwork, device: DeviceIdentity, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.network = network
        self.device = device
        self.sleep = sleep
    }

    func attach(_ model: AppModel) { self.model = model }

    // MARK: - Sync between devices that hold the vault

    /// Advertises this device and browses for devices with the same vault.
    public func startSync() {
        guard let key = model?.vault?.syncKey else { return }
        let session = beginSession()
        let advertisement = SyncAdvertisement.sync(syncKey: key, instance: instanceID, kind: device.kind)
        let listening = listen(psk: key, advertisement: advertisement, session: session) { [weak self] connection in
            guard let self else { return connection.close() }
            await self.handleIncomingSync(connection, session: session)
        }
        guard listening else { return }
        startBrowsing(session: session) { $0.belongs(toVaultWith: key) }
    }

    /// Syncs with a peer (this device initiates).
    public func sync(with peer: SyncBrowser.Peer) async {
        // Only the key is captured, not a copy of the vault, so nothing outlives a lock.
        guard let model, let key = model.vault?.syncKey else { return }
        let session = session
        status = .working("Syncing with \(peer.displayName)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: key)
        track(connection)
        defer { untrack(connection) }
        do {
            try await connection.open()
            let reply = try await SyncProtocol.initiateSync(on: connection, file: model.sealedVault(), device: device.name)
            // Merged even if the sheet was closed meanwhile: the peer already has our records.
            let changed = try model.mergeFromPeer(file: reply.file)
            if session == self.session { status = .succeeded(summary(changed: changed, peer: reply.device ?? peer.displayName)) }
        } catch {
            if session == self.session { status = .failed(error.localizedDescription) }
        }
    }

    private func handleIncomingSync(_ connection: SyncConnection, session: Int) async {
        guard await authenticate(connection, session: session) else { return }
        defer { untrack(connection) }
        let result = ResponderResult()
        do {
            try await SyncProtocol.respondToSync(on: connection, device: device.name) { [weak self] file, peer in
                try await MainActor.run {
                    guard let self, let model = self.model, session == self.session else { throw AppError.locked }
                    result.changed = try model.mergeFromPeer(file: file)
                    result.peer = peer
                    return try model.sealedVault()
                }
            }
            if session == self.session, let changed = result.changed {
                status = .succeeded(summary(changed: changed, peer: result.peer ?? "another device"))
            }
        } catch {
            if session == self.session { status = .failed(error.localizedDescription) }
        }
    }

    private func summary(changed: Int, peer: String) -> String {
        var text = changed == 0 ? "Up to date with \(peer)." : "Synced with \(peer): \(itemCount(changed)) updated."
        let horizon = Date().addingTimeInterval(Self.clockSkewTolerance)
        if model?.payload?.records.contains(where: { $0.modifiedAt > horizon }) == true {
            text += " Some items are dated in the future: check the date and time on your devices."
        }
        return text
    }

    // MARK: - Pairing a new device

    /// Existing device: offers the vault to a new device that enters the shown code, for a
    /// limited time, to one device, with a limited number of wrong attempts.
    public func startPairingOffer() {
        guard model?.vault != nil else { return }
        let session = beginSession()
        let code = SyncCrypto.makePairingCode()
        guard let key = SyncCrypto.pairingKey(code: code) else { return }
        let listening = listen(psk: key, advertisement: .pairing(instance: instanceID, kind: device.kind), session: session) { [weak self] connection in
            guard let self else { return connection.close() }
            await self.handlePairingRequest(connection, session: session)
        }
        guard listening else { return }
        pairingCode = code
        let sleep = sleep
        pairingExpiry = Task { [weak self] in
            try? await sleep(Self.pairingWindow)
            guard !Task.isCancelled, let self, self.session == session else { return }
            self.stop()
            self.status = .failed("The pairing code expired. Start again to get a new one.")
        }
    }

    private func handlePairingRequest(_ connection: SyncConnection, session: Int) async {
        guard !pairingClaimed else { return connection.close() }
        guard await authenticate(connection, session: session, countingFailures: true) else { return }
        defer { untrack(connection) }
        // The first device that proves it knows the code gets the vault; nobody else does.
        guard !pairingClaimed, let model else { return }
        pairingClaimed = true
        do {
            let joiner = try await SyncProtocol.answerPairing(on: connection, device: device.name, file: model.sealedVault())
            guard session == self.session else { return }
            stop()
            status = .succeeded("Sent the vault to \(joiner ?? "the new device"). Unlock it there with your master password.")
        } catch {
            guard session == self.session else { return }
            stop()
            status = .failed("Pairing did not finish: \(error.localizedDescription) Start again to get a new code.")
        }
    }

    /// New device: looks for devices offering pairing.
    public func startLookingForPairingOffers() {
        let session = beginSession()
        startBrowsing(session: session) { $0.mode == .pair }
    }

    /// New device: fetches the vault from `peer` using the code shown there, and replaces the
    /// local vault with it. Returns true on success. Cancelling the calling task (or stopping)
    /// before the vault has arrived leaves everything unchanged.
    public func join(_ peer: SyncBrowser.Peer, code: String) async -> Bool {
        guard let model else { return false }
        guard let key = SyncCrypto.pairingKey(code: code) else {
            status = .failed("Enter the full code shown on the other device.")
            return false
        }
        let session = session
        status = .working("Receiving the vault from \(peer.displayName)…")
        let connection = SyncConnection(endpoint: peer.endpoint, psk: key)
        track(connection)
        defer { untrack(connection) }
        let file: Data
        do {
            try await connection.open(timeout: .seconds(10))
            file = try await SyncProtocol.requestPairing(on: connection, device: device.name)
        } catch SyncError.handshakeFailed, SyncError.timedOut {
            if session == self.session { status = .failed("Wrong code, or the other device stopped offering its vault.") }
            return false
        } catch {
            if session == self.session { status = Task.isCancelled ? .idle : .failed(error.localizedDescription) }
            return false
        }
        guard !Task.isCancelled, session == self.session else {
            if session == self.session { status = .idle }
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

    /// Stops listening and browsing and closes every connection; keeps the last status visible.
    public func stop() {
        session += 1
        pairingExpiry?.cancel()
        pairingExpiry = nil
        listener?.stop()
        listener = nil
        browser?.stop()
        browser = nil
        for connection in connections.values { connection.close() }
        connections = [:]
        pendingIncoming = 0
        peers = []
        pairingCode = nil
        pairingFailures = 0
        pairingClaimed = false
    }

    /// Stops everything and clears the status.
    public func reset() {
        stop()
        status = .idle
    }

    /// Ends the current session and starts a new one, under a new instance ID.
    private func beginSession() -> Int {
        reset()
        instanceID = SyncAdvertisement.makeInstanceID()
        return session
    }

    /// Completes the TLS handshake of an incoming connection, with limits: at most
    /// `maxPendingConnections` at once, `handshakeTimeout` each. Failures are not shown (anyone
    /// on the network can cause them), except wrong pairing codes when `countingFailures`.
    /// Returns true if the peer authenticated; the connection is then tracked.
    private func authenticate(_ connection: SyncConnection, session: Int, countingFailures: Bool = false) async -> Bool {
        guard session == self.session, pendingIncoming < Self.maxPendingConnections else {
            connection.close()
            return false
        }
        pendingIncoming += 1
        track(connection)
        var authenticated = false
        do {
            try await connection.open(timeout: Self.handshakeTimeout)
            authenticated = true
        } catch SyncError.handshakeFailed {
            if countingFailures { countPairingFailure(session: session) }
        } catch {
            // Closed, timed out or cancelled: not a guess.
        }
        if session == self.session { pendingIncoming -= 1 }
        guard authenticated, session == self.session else {
            untrack(connection)
            return false
        }
        return true
    }

    private func countPairingFailure(session: Int) {
        // Once a device has the vault on its way, stray failures can't stop the transfer.
        guard session == self.session, !pairingClaimed else { return }
        pairingFailures += 1
        if pairingFailures >= Self.maxPairingFailures {
            stop()
            status = .failed("Pairing stopped after \(Self.maxPairingFailures) wrong codes. If you didn't enter them, a device nearby may be trying to connect. Start again to get a new code.")
        }
    }

    /// Starts a listener for `psk`; returns false (with a status) if it can't be created.
    private func listen(psk: SymmetricKey, advertisement: SyncAdvertisement, session: Int,
                        onConnection: @escaping @MainActor @Sendable (SyncConnection) async -> Void) -> Bool {
        do {
            let created = try network.makeListener(
                psk: psk,
                advertisement: advertisement,
                onFailure: { [weak self] error in
                    Task { @MainActor in self?.listenerFailed(error, session: session) }
                },
                onConnection: { connection in
                    Task { @MainActor in await onConnection(connection) }
                }
            )
            listener = created
            Task { [weak self] in
                do {
                    try await created.startListening()
                } catch {
                    self?.listenerFailed(error, session: session)
                }
            }
            return true
        } catch {
            status = .failed("Could not listen for other devices: \(error.localizedDescription)")
            return false
        }
    }

    private func listenerFailed(_ error: Error, session: Int) {
        guard session == self.session else { return }
        stop()
        status = .failed("Stopped listening for other devices: \(error.localizedDescription)")
    }

    private func startBrowsing(session: Int, filter: @escaping @Sendable (SyncAdvertisement) -> Bool) {
        let ownID = instanceID
        let created = network.makeBrowser(
            onChange: { [weak self] found in
                let matching = found.filter { $0.advertisement.instance != ownID && filter($0.advertisement) }
                Task { @MainActor in
                    guard let self, self.session == session else { return }
                    self.peers = matching
                }
            },
            onFailure: { [weak self] error in
                Task { @MainActor in
                    guard let self, self.session == session else { return }
                    self.status = .failed("Could not look for devices: \(error.localizedDescription)")
                }
            }
        )
        browser = created
        created.start()
    }

    private func track(_ connection: SyncConnection) {
        connections[ObjectIdentifier(connection)] = connection
    }

    private func untrack(_ connection: SyncConnection) {
        connection.close()
        connections[ObjectIdentifier(connection)] = nil
    }
}

/// Carries results out of the responder's merge callback.
private final class ResponderResult: @unchecked Sendable {
    var peer: String?
    var changed: Int?
}
