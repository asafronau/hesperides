import CryptoKit
import Foundation
import Network
import os

/// Connection states and errors only; never keys, codes or vault data.
let syncLog = Logger(subsystem: "org.hesperides", category: "sync")

public enum SyncError: Error, Equatable, Sendable, LocalizedError {
    /// The TLS handshake was rejected: the other side holds a different key (another vault,
    /// another master password, or a wrong pairing code).
    case handshakeFailed(String)
    case connectionFailed(String)
    case connectionClosed
    case timedOut
    case messageTooLarge
    case protocolViolation(String)
    case remote(String)

    public var errorDescription: String? {
        switch self {
        case .handshakeFailed: "The other device rejected the connection. It has a different vault or master password, or the code is wrong."
        case .connectionFailed(let reason): "Could not connect: \(reason)"
        case .connectionClosed: "The other device closed the connection."
        case .timedOut: "The other device did not respond in time."
        case .messageTooLarge: "The other device sent too much data."
        case .protocolViolation(let what): "Unexpected response from the other device (\(what))."
        case .remote(let message): message
        }
    }
}

/// Network.framework plumbing: TLS with a pre-shared key, Bonjour advertising/browsing,
/// and length-prefixed messages.
public enum SyncTransport {
    public static let serviceType = "_hesperides._tcp"
    static let maxMessageSize = 64 << 20
    static let pskIdentity = "hesperides"

    /// TLS-PSK parameters. Both sides must hold the same key, so the handshake itself
    /// authenticates the peer. Pinned to TLS 1.2 with a single forward-secret ECDHE-PSK suite.
    /// Peer-to-peer (AWDL) is off: sync only works over a network both devices are on.
    public static func parameters(psk: SymmetricKey) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(pskIdentity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.connectionTimeout = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }
}

/// One-shot latch so continuation-based callbacks resume exactly once.
private final class Once: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()
    func callAsFunction() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }

    var hasFired: Bool {
        lock.lock(); defer { lock.unlock() }
        return fired
    }
}

/// A connection that exchanges length-prefixed messages.
///
/// Every wait is bounded: on timeout or task cancellation the underlying connection is
/// cancelled, which makes Network.framework complete the pending callback, so no
/// continuation is left hanging.
public final class SyncConnection: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "org.hesperides.sync.connection")

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// Outgoing connection. IPv4 only: a Bonjour name usually resolves to several IPv6
    /// addresses as well, and after a rejected handshake Network.framework silently keeps
    /// trying those, so a wrong code would only surface as a timeout.
    public convenience init(endpoint: NWEndpoint, psk: SymmetricKey) {
        let parameters = SyncTransport.parameters(psk: psk)
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        self.init(NWConnection(to: endpoint, using: parameters))
    }

    /// Starts the connection and waits until the TLS handshake has completed.
    /// `.waiting` (e.g. while iOS asks for Local Network permission) is not treated as
    /// failure; the timeout bounds it.
    public func open(timeout: Duration = .seconds(15)) async throws {
        try await bounded(timeout) { [connection, queue] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                connection.stateUpdateHandler = { state in
                    syncLog.debug("connection state: \(String(describing: state), privacy: .public)")
                    switch state {
                    case .ready:
                        if once() { continuation.resume() }
                    case .failed(let error):
                        if once() { continuation.resume(throwing: Self.syncError(error)) }
                        connection.cancel()
                    case .waiting(let error) where Self.isRejection(error):
                        // Network.framework would otherwise keep retrying a rejected handshake.
                        if once() { continuation.resume(throwing: Self.syncError(error)) }
                        connection.cancel()
                    case .cancelled:
                        if once() { continuation.resume(throwing: SyncError.connectionClosed) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    /// Errors that mean "the peer refused or closed" rather than "network not ready yet".
    static func isRejection(_ error: NWError) -> Bool {
        switch error {
        case .tls: return true
        case .posix(let code): return [.ECONNRESET, .ECONNABORTED, .ECONNREFUSED, .EPIPE].contains(code)
        default: return false
        }
    }

    /// A TLS error means a key mismatch; anything else is a plain connection problem.
    static func syncError(_ error: NWError) -> SyncError {
        if case .tls = error { return .handshakeFailed(error.localizedDescription) }
        return .connectionFailed(error.localizedDescription)
    }

    public func send(_ message: Data, timeout: Duration = .seconds(30)) async throws {
        guard message.count <= SyncTransport.maxMessageSize else { throw SyncError.messageTooLarge }
        var buffer = Data()
        buffer.appendBigEndian(UInt32(message.count))
        buffer.append(message)
        let frame = buffer
        try await bounded(timeout) { [connection] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: frame, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: SyncError.connectionFailed(error.localizedDescription)) } else { continuation.resume() }
                })
            }
        }
    }

    public func receive(timeout: Duration = .seconds(30)) async throws -> Data {
        try await bounded(timeout) { [self] in
            let header = try await receiveExactly(4)
            let n = Int(header.uint32BE(at: 0))
            guard n <= SyncTransport.maxMessageSize else { throw SyncError.messageTooLarge }
            return n == 0 ? Data() : try await receiveExactly(n)
        }
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: SyncError.connectionFailed(error.localizedDescription))
                } else if let data, data.count == count {
                    continuation.resume(returning: Data(data))
                } else {
                    continuation.resume(throwing: SyncError.connectionClosed)
                }
            }
        }
    }

    /// Runs `operation`; on timeout or cancellation, cancels the connection so it finishes.
    private func bounded<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try await withTimeout(timeout, onTimeout: { [connection] in connection.cancel() }, operation)
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    public func close() {
        connection.cancel()
    }
}

/// Accepts incoming sync connections and (optionally) advertises them over Bonjour.
public final class SyncListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "org.hesperides.sync.listener")
    private let onFailure: @Sendable (Error) -> Void

    /// - Parameters:
    ///   - advertisement: what to publish over Bonjour, or nil to listen without advertising (tests).
    ///   - loopbackOnly: listen on 127.0.0.1 only (tests).
    ///   - onFailure: called if the listener fails after it has started (e.g. network change).
    public init(
        psk: SymmetricKey,
        advertisement: SyncAdvertisement?,
        loopbackOnly: Bool = false,
        onFailure: @escaping @Sendable (Error) -> Void = { _ in },
        onConnection: @escaping @Sendable (SyncConnection) -> Void
    ) throws {
        let parameters = SyncTransport.parameters(psk: psk)
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        } else {
            // Refuse connections from outside the local network.
            parameters.acceptLocalOnly = true
        }
        listener = try NWListener(using: parameters)
        if let advertisement {
            listener.service = NWListener.Service(
                name: advertisement.serviceName, type: SyncTransport.serviceType, domain: nil,
                txtRecord: NWTXTRecord(advertisement.txtRecord)
            )
        }
        self.onFailure = onFailure
        listener.newConnectionHandler = { connection in
            onConnection(SyncConnection(connection))
        }
    }

    /// Starts listening and returns the port once ready.
    @discardableResult
    public func start(timeout: Duration = .seconds(10)) async throws -> UInt16 {
        let listener = listener
        let onFailure = onFailure
        return try await withTaskCancellationHandler {
            try await withTimeout(timeout, onTimeout: { listener.cancel() }) { [queue] in
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
                    let once = Once()
                    listener.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if once() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                        case .failed(let error):
                            let failure = SyncError.connectionFailed(error.localizedDescription)
                            if once() { continuation.resume(throwing: failure) } else { onFailure(failure) }
                            listener.cancel()
                        case .cancelled:
                            if once() { continuation.resume(throwing: SyncError.connectionClosed) }
                        default:
                            break
                        }
                    }
                    listener.start(queue: queue)
                }
            }
        } onCancel: {
            listener.cancel()
        }
    }

    public func stop() {
        listener.cancel()
    }
}

/// Discovers Hesperides devices on the local network.
public final class SyncBrowser: @unchecked Sendable {
    public struct Peer: Identifiable, Hashable, Sendable {
        public let endpoint: NWEndpoint
        public let advertisement: SyncAdvertisement
        /// The advertised instance plus where it was found: anyone can advertise any
        /// instance, so two rows with the same name must still be distinct.
        public var id: String { "\(advertisement.instance)@\(endpoint.debugDescription)" }
        /// e.g. "Mac · 3F9A"
        public var displayName: String { advertisement.displayName }

        public init(endpoint: NWEndpoint, advertisement: SyncAdvertisement) {
            self.endpoint = endpoint
            self.advertisement = advertisement
        }

        public static func == (a: Peer, b: Peer) -> Bool { a.id == b.id && a.endpoint == b.endpoint }
        public func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "org.hesperides.sync.browser")

    public init(onChange: @escaping @Sendable ([Peer]) -> Void, onFailure: @escaping @Sendable (Error) -> Void = { _ in }) {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: SyncTransport.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { results, _ in
            let peers = results.compactMap { result -> Peer? in
                guard case .bonjour(let record) = result.metadata,
                      let advertisement = SyncAdvertisement(txt: record.dictionary)
                else { return nil }
                return Peer(endpoint: result.endpoint, advertisement: advertisement)
            }
            let unique = Dictionary(peers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
            onChange(unique.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) })
        }
        browser.stateUpdateHandler = { state in
            if case .failed(let error) = state { onFailure(SyncError.connectionFailed(error.localizedDescription)) }
        }
    }

    public func start() { browser.start(queue: queue) }
    public func stop() { browser.cancel() }
}

/// Runs `operation`; if it takes longer than `timeout`, calls `onTimeout` (which must make the
/// operation finish, e.g. by cancelling its connection) and throws `SyncError.timedOut`, also
/// when the operation then fails with another error caused by the cancellation.
func withTimeout<T: Sendable>(
    _ timeout: Duration,
    onTimeout: @escaping @Sendable () -> Void = {},
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let timedOut = Once()
    return try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            do {
                return try await operation()
            } catch {
                if timedOut.hasFired { throw SyncError.timedOut }
                throw error
            }
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            _ = timedOut()
            onTimeout()
            throw SyncError.timedOut
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
