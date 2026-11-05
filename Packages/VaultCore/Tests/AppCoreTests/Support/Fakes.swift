import AppCore
import CryptoKit
import Foundation
import Network
import VaultCore

/// A clipboard that records what was written. `otherAppCopies()` simulates another app;
/// `rewriteKeepingMarker()` a clipboard manager that rewrites our item.
final class FakePasteboard: Pasteboard {
    private(set) var changeCount = 0
    private(set) var contents: String?
    private(set) var currentMarker: ClipboardMarker?

    func writeSecret(_ value: String, marker: ClipboardMarker) {
        changeCount += 1
        contents = value
        currentMarker = marker
    }

    func clear() {
        changeCount += 1
        contents = nil
        currentMarker = nil
    }

    func otherAppCopies(_ value: String) {
        changeCount += 1
        contents = value
        currentMarker = nil
    }

    func rewriteKeepingMarker() {
        changeCount += 1
    }
}

/// Monotonic time that only moves when the test says so.
final class ManualClock {
    private(set) var now = ContinuousClock.now
    func advance(by duration: Duration) { now += duration }
}

/// Sleeps that last until the test wakes them, so timeouts (clipboard clearing, toasts,
/// pairing expiry) can be tested without waiting.
nonisolated final class TestSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, Error>)] = [:]
    private var cancelledEarly: Set<UUID> = []

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if cancelledEarly.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[id] = (duration, continuation)
                    }
                }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let waiter = waiters.removeValue(forKey: id) else {
                    cancelledEarly.insert(id)
                    return nil
                }
                return waiter.continuation
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// Durations of the sleeps currently waiting.
    var pending: [Duration] { lock.withLock { waiters.values.map(\.duration).sorted() } }

    /// Waits until a sleep of at least `duration` has started (the code under test starts
    /// them on its own tasks), then ends all such sleeps.
    func wakeOnceWaiting(atLeast duration: Duration) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !pending.contains(where: { $0 >= duration }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        wake(atLeast: duration)
    }

    /// Ends the sleeps that are at least `duration` long (all of them by default).
    func wake(atLeast duration: Duration = .zero) {
        let woken = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            let ids = waiters.filter { $0.value.duration >= duration }.map(\.key)
            return ids.compactMap { waiters.removeValue(forKey: $0)?.continuation }
        }
        for continuation in woken { continuation.resume() }
    }

    deinit {
        for waiter in waiters.values { waiter.continuation.resume(throwing: CancellationError()) }
    }
}

/// A stand-in for the local network: listeners bind to 127.0.0.1 (real TLS, no Bonjour) and
/// every browser created from the same instance sees every started listener.
nonisolated final class LoopbackNetwork: SyncNetwork, @unchecked Sendable {
    private let lock = NSLock()
    private var advertised: [UUID: SyncBrowser.Peer] = [:]
    private var browsers: [UUID: @Sendable ([SyncBrowser.Peer]) -> Void] = [:]

    func makeListener(
        psk: SymmetricKey,
        advertisement: SyncAdvertisement,
        onFailure: @escaping @Sendable (Error) -> Void,
        onConnection: @escaping @Sendable (SyncConnection) -> Void
    ) throws -> any SyncListening {
        let listener = try SyncListener(psk: psk, advertisement: nil, loopbackOnly: true, onFailure: onFailure, onConnection: onConnection)
        return LoopbackListener(network: self, listener: listener, advertisement: advertisement)
    }

    func makeBrowser(
        onChange: @escaping @Sendable ([SyncBrowser.Peer]) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) -> any SyncBrowsing {
        LoopbackBrowser(network: self, onChange: onChange)
    }

    /// Everything currently advertised (as a browser would see it, unfiltered).
    var advertisedPeers: [SyncBrowser.Peer] { lock.withLock { Array(advertised.values) } }

    fileprivate func publish(_ id: UUID, _ peer: SyncBrowser.Peer?) {
        let (peers, callbacks) = lock.withLock {
            advertised[id] = peer
            return (Array(advertised.values), Array(browsers.values))
        }
        for callback in callbacks { callback(peers) }
    }

    fileprivate func addBrowser(_ id: UUID, _ onChange: @escaping @Sendable ([SyncBrowser.Peer]) -> Void) {
        let peers = lock.withLock {
            browsers[id] = onChange
            return Array(advertised.values)
        }
        onChange(peers)
    }

    fileprivate func removeBrowser(_ id: UUID) {
        _ = lock.withLock { browsers.removeValue(forKey: id) }
    }
}

nonisolated private final class LoopbackListener: SyncListening, @unchecked Sendable {
    let id = UUID()
    let network: LoopbackNetwork
    let listener: SyncListener
    let advertisement: SyncAdvertisement

    init(network: LoopbackNetwork, listener: SyncListener, advertisement: SyncAdvertisement) {
        self.network = network
        self.listener = listener
        self.advertisement = advertisement
    }

    func startListening() async throws {
        let port = try await listener.start()
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        network.publish(id, SyncBrowser.Peer(endpoint: endpoint, advertisement: advertisement))
    }

    func stop() {
        listener.stop()
        network.publish(id, nil)
    }
}

nonisolated private final class LoopbackBrowser: SyncBrowsing, @unchecked Sendable {
    let id = UUID()
    let network: LoopbackNetwork
    let onChange: @Sendable ([SyncBrowser.Peer]) -> Void

    init(network: LoopbackNetwork, onChange: @escaping @Sendable ([SyncBrowser.Peer]) -> Void) {
        self.network = network
        self.onChange = onChange
    }

    func start() { network.addBrowser(id, onChange) }
    func stop() { network.removeBrowser(id) }
}
