import CryptoKit
import Foundation
import Network

public enum SyncError: Error, Equatable, Sendable, LocalizedError {
    case connectionFailed(String)
    case connectionClosed
    case timedOut
    case messageTooLarge
    case protocolViolation(String)
    case remote(String)

    public var errorDescription: String? {
        switch self {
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

    /// TLS-PSK parameters restricted to the local network. Both sides must hold the same key,
    /// so the handshake itself authenticates the peer.
    public static func parameters(psk: SymmetricKey) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(pskIdentity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.connectionTimeout = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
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
}

/// A connection that exchanges length-prefixed messages.
public final class SyncConnection: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "org.hesperides.sync.connection")

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    public convenience init(endpoint: NWEndpoint, psk: SymmetricKey) {
        self.init(NWConnection(to: endpoint, using: SyncTransport.parameters(psk: psk)))
    }

    /// Starts the connection and waits until the TLS handshake has completed.
    public func open(timeout: Duration = .seconds(15)) async throws {
        try await withTimeout(timeout) { [connection, queue] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once() { continuation.resume() }
                    case .failed(let error), .waiting(let error):
                        // A PSK mismatch shows up as a TLS failure here.
                        if once() { continuation.resume(throwing: SyncError.connectionFailed(error.localizedDescription)) }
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

    public func send(_ message: Data) async throws {
        guard message.count <= SyncTransport.maxMessageSize else { throw SyncError.messageTooLarge }
        var frame = Data()
        let n = UInt32(message.count)
        frame.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        frame.append(message)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: SyncError.connectionFailed(error.localizedDescription)) } else { continuation.resume() }
            })
        }
    }

    public func receive(timeout: Duration = .seconds(30)) async throws -> Data {
        try await withTimeout(timeout) { [self] in
            let header = try await receiveExactly(4)
            let n = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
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
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: SyncError.connectionClosed)
                }
            }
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

    /// - Parameters:
    ///   - serviceName: Bonjour name to advertise, or nil to listen without advertising (tests).
    ///   - txt: Bonjour TXT record entries.
    ///   - loopbackOnly: listen on 127.0.0.1 only (tests).
    public init(
        psk: SymmetricKey,
        serviceName: String?,
        txt: [String: String] = [:],
        loopbackOnly: Bool = false,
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
        if let serviceName {
            listener.service = NWListener.Service(name: serviceName, type: SyncTransport.serviceType, domain: nil, txtRecord: NWTXTRecord(txt))
        }
        listener.newConnectionHandler = { connection in
            onConnection(SyncConnection(connection))
        }
    }

    /// Starts listening and returns the port once ready.
    @discardableResult
    public func start() async throws -> UInt16 {
        try await withTimeout(.seconds(10)) { [listener, queue] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
                let once = Once()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                    case .failed(let error), .waiting(let error):
                        if once() { continuation.resume(throwing: SyncError.connectionFailed(error.localizedDescription)) }
                    case .cancelled:
                        if once() { continuation.resume(throwing: SyncError.connectionClosed) }
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
        }
    }

    public func stop() {
        listener.cancel()
    }
}

/// Discovers Hesperides devices on the local network.
public final class SyncBrowser: @unchecked Sendable {
    public struct Peer: Identifiable, Hashable, Sendable {
        public let name: String
        public let endpoint: NWEndpoint
        public let txt: [String: String]
        public var id: String { name }
    }

    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "org.hesperides.sync.browser")

    public init(onChange: @escaping @Sendable ([Peer]) -> Void) {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: SyncTransport.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { results, _ in
            let peers = results.compactMap { result -> Peer? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case .bonjour(let record) = result.metadata { txt = record.dictionary }
                return Peer(name: name, endpoint: result.endpoint, txt: txt)
            }
            onChange(peers.sorted { $0.name < $1.name })
        }
    }

    public func start() { browser.start(queue: queue) }
    public func stop() { browser.cancel() }
}

/// Runs `operation`, failing with `SyncError.timedOut` if it takes longer than `timeout`.
func withTimeout<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw SyncError.timedOut
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
