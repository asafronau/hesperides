import AppCore
import Foundation
import Testing
import VaultCore

/// One simulated device running the app: an `AppModel` on its own temporary directory, with
/// a fake clipboard, a manual clock, controllable sleeps and a (shared) loopback network.
/// Tests talk to `model` through its public API only, so they survive refactoring inside it.
final class TestDevice {
    let directory: URL
    let pasteboard = FakePasteboard()
    let clock = ManualClock()
    let sleeper = TestSleeper()
    let model: AppModel

    init(name: String = "Test Mac", kind: String = "Mac", network: LoopbackNetwork = LoopbackNetwork()) {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "AppCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let clock = clock
        let sleeper = sleeper
        model = AppModel(dependencies: AppDependencies(
            repository: VaultRepository(directory: directory),
            pasteboard: pasteboard,
            network: network,
            device: DeviceIdentity(kind: kind, name: name),
            now: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            makeKDF: { fastKDF() }
        ))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A device with a new, unlocked vault.
    static func withVault(password: String = defaultPassword, name: String = "Test Mac", kind: String = "Mac",
                          network: LoopbackNetwork = LoopbackNetwork()) async throws -> TestDevice {
        let device = TestDevice(name: name, kind: kind, network: network)
        try await device.model.createVault(password: password)
        return device
    }

    /// The vault as saved on disk, opened independently of the model.
    func vaultOnDisk(password: String = defaultPassword) throws -> UnlockedVault {
        try UnlockedVault.open(file: model.repository.readVault(), password: password)
    }

    /// Saves a new record through the editor flow, as the UI does; returns it as stored.
    @discardableResult
    func add(_ record: Record) throws -> Record {
        try model.save(record, in: AppModel.EditSession(record: record, isNew: true))
        return try #require(model.payload?.record(record.id))
    }

    var activeTitles: Set<String> { Set(model.payload?.activeRecords.map(\.title) ?? []) }
}

let defaultPassword = "correct horse battery"

/// The weakest Argon2 settings the format allows: fast tests that still pass validation.
nonisolated func fastKDF() -> KDFParameters {
    KDFParameters(memoryKiB: KDFParameters.minimumMemoryKiB, iterations: KDFParameters.minimumIterations,
                  parallelism: 1, salt: Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }))
}

func login(_ title: String, username: String = "user@example.com", password: String = "fake-P4ss!") -> Record {
    Record(template: Templates.login, title: title, fields: [
        Templates.FieldID.username: username,
        Templates.FieldID.password: password,
    ])
}

func note(_ title: String, text: String = "fake note") -> Record {
    Record(template: Templates.note, title: title, fields: [Templates.FieldID.notes: text])
}

/// Waits (polling) until `condition` holds; false on timeout. For effects that happen on
/// other tasks (network callbacks, woken sleeps).
func eventually(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
