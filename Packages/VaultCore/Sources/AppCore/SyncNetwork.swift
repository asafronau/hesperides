import CryptoKit
import Foundation
import VaultCore

/// A listener for incoming sync or pairing connections.
nonisolated public protocol SyncListening: AnyObject, Sendable {
    /// Returns once the listener is ready (and advertised).
    func startListening() async throws
    func stop()
}

/// Discovery of other devices.
nonisolated public protocol SyncBrowsing: AnyObject, Sendable {
    func start()
    func stop()
}

/// How `SyncCoordinator` reaches other devices: Bonjour on the local network in the app,
/// loopback in tests.
nonisolated public protocol SyncNetwork: Sendable {
    func makeListener(
        psk: SymmetricKey,
        advertisement: SyncAdvertisement,
        onFailure: @escaping @Sendable (Error) -> Void,
        onConnection: @escaping @Sendable (SyncConnection) -> Void
    ) throws -> any SyncListening

    func makeBrowser(
        onChange: @escaping @Sendable ([SyncBrowser.Peer]) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) -> any SyncBrowsing
}

/// The local network, via Bonjour.
nonisolated public struct BonjourSyncNetwork: SyncNetwork {
    public init() {}

    public func makeListener(
        psk: SymmetricKey,
        advertisement: SyncAdvertisement,
        onFailure: @escaping @Sendable (Error) -> Void,
        onConnection: @escaping @Sendable (SyncConnection) -> Void
    ) throws -> any SyncListening {
        try SyncListener(psk: psk, advertisement: advertisement, onFailure: onFailure, onConnection: onConnection)
    }

    public func makeBrowser(
        onChange: @escaping @Sendable ([SyncBrowser.Peer]) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) -> any SyncBrowsing {
        SyncBrowser(onChange: onChange, onFailure: onFailure)
    }
}

nonisolated extension SyncListener: SyncListening {
    /// Long enough for the user to answer the Local Network permission prompt.
    public func startListening() async throws {
        try await start(timeout: .seconds(60))
    }
}

nonisolated extension SyncBrowser: SyncBrowsing {}
