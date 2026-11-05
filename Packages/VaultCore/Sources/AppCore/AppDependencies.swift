import Foundation
import VaultCore

/// Everything `AppModel` needs from the outside world. `.live()` is the real app; tests pass
/// fakes (a temporary directory, a fake pasteboard, a manual clock, a loopback network).
public struct AppDependencies {
    public var repository: VaultRepository
    public var pasteboard: any Pasteboard
    public var network: any SyncNetwork
    public var device: DeviceIdentity
    /// Monotonic time for auto-lock. `ContinuousClock` keeps counting while the device sleeps
    /// and ignores changes to the wall clock, so setting the clock back can't keep a vault open.
    public var now: () -> ContinuousClock.Instant
    /// Waits before clearing the clipboard or hiding a toast.
    public var sleep: @Sendable (Duration) async throws -> Void
    /// Argon2 settings for new vaults and password changes; nil means the recommended ones.
    public var makeKDF: @Sendable () -> KDFParameters?

    public init(
        repository: VaultRepository,
        pasteboard: any Pasteboard,
        network: any SyncNetwork,
        device: DeviceIdentity,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makeKDF: @escaping @Sendable () -> KDFParameters? = { nil }
    ) {
        self.repository = repository
        self.pasteboard = pasteboard
        self.network = network
        self.device = device
        self.now = now
        self.sleep = sleep
        self.makeKDF = makeKDF
    }

    /// The real app: the vault in `directory`, the system clipboard, Bonjour.
    public static func live(directory: URL = VaultRepository.defaultDirectory) -> AppDependencies {
        AppDependencies(
            repository: VaultRepository(directory: directory),
            pasteboard: SystemPasteboard(),
            network: BonjourSyncNetwork(),
            device: .current
        )
    }
}
