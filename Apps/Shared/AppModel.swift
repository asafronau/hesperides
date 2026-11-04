import Foundation
import Observation
import VaultCore

/// App-wide state: owns the unlocked vault (only while unlocked), persistence and auto-lock.
@Observable
final class AppModel {
    enum Phase: Equatable {
        case needsSetup
        case locked
        case unlocked
    }

    struct EditSession: Identifiable {
        var record: Record
        var isNew: Bool
        var id: UUID { record.id }
    }

    private(set) var phase: Phase
    /// The decrypted vault. Non-nil only while unlocked; set to nil to lock.
    private(set) var vault: UnlockedVault?

    // UI routing that menu commands also drive.
    var editing: EditSession?
    var showGenerator = false
    var showSync = false
    /// Which tab the Sync sheet opens on.
    var syncSheetMode: SyncView.Mode = .sync
    var showSettings = false
    var toast: String?
    /// Set when a new record is saved, so the list can select it.
    var lastCreatedID: UUID?
    var alertMessage: String?

    let repository: VaultRepository
    let clipboard = Clipboard()
    let sync = SyncCoordinator()

    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var lockTimer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(repository: VaultRepository? = nil) {
        let repo = repository ?? VaultRepository(directory: (try? VaultRepository.defaultDirectory())
            ?? FileManager.default.temporaryDirectory.appending(path: "Hesperides"))
        self.repository = repo
        phase = repo.vaultExists ? .locked : .needsSetup
        sync.attach(self)
    }

    var payload: VaultPayload? { vault?.payload }
    var settings: VaultSettings { vault?.payload.settings ?? VaultSettings() }
    var isReadOnly: Bool { vault?.isReadOnly ?? false }

    // MARK: - Create / unlock / lock

    func createVault(password: String) async throws {
        let vault = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.create(password: password)
        }.value
        try repository.write(vault.sealed())
        didUnlock(vault)
    }

    func unlock(password: String) async throws {
        let file = try repository.readVault()
        let vault = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.open(file: file, password: password)
        }.value
        didUnlock(vault)
    }

    private func didUnlock(_ vault: UnlockedVault) {
        self.vault = vault
        phase = .unlocked
        if self.vault?.payload.purgeExpiredTrash() == true { save() }
        noteActivity()
        startLockTimer()
    }

    func lock() {
        guard phase == .unlocked else { return }
        sync.reset()
        editing = nil
        showGenerator = false
        showSync = false
        showSettings = false
        toast = nil
        vault = nil
        clipboard.clearIfOurs()
        lockTimer?.invalidate()
        lockTimer = nil
        phase = .locked
    }

    // MARK: - Auto-lock

    /// Called on every user input event inside the app.
    func noteActivity() {
        lastActivity = Date()
    }

    private func startLockTimer() {
        lockTimer?.invalidate()
        lockTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInactivity() }
        }
    }

    func checkInactivity(now: Date = Date()) {
        guard phase == .unlocked else { return }
        if now.timeIntervalSince(lastActivity) >= TimeInterval(settings.autoLockSeconds) {
            lock()
        }
    }

    // MARK: - Persistence

    private func save() {
        guard let vault, !vault.isReadOnly else { return }
        do {
            try repository.write(vault.sealed())
        } catch {
            alertMessage = "Could not save: \(error.localizedDescription)"
        }
    }

    private func mutate(_ change: (inout VaultPayload) -> Void) {
        guard vault != nil, !isReadOnly else { return }
        change(&vault!.payload)
        save()
    }

    // MARK: - Records

    func newRecord(template: RecordTemplate) {
        guard !isReadOnly else { return }
        editing = EditSession(record: Record(template: template, title: ""), isNew: true)
    }

    func edit(_ record: Record) {
        guard !isReadOnly else { return }
        editing = EditSession(record: record, isNew: false)
    }

    func saveRecord(_ record: Record, isNew: Bool) {
        mutate { $0.upsert(record) }
        editing = nil
        if isNew { lastCreatedID = record.id }
    }

    func toggleFavorite(_ id: UUID) {
        guard var record = payload?.record(id) else { return }
        record.favorite.toggle()
        mutate { $0.upsert(record) }
    }

    func trash(_ id: UUID) { mutate { $0.trash(id) } }
    func restore(_ id: UUID) { mutate { $0.restore(id) } }
    func purge(_ id: UUID) { mutate { $0.purge(id) } }

    func emptyTrash() {
        mutate { payload in
            for record in payload.trashedRecords { payload.purge(record.id) }
        }
    }

    // MARK: - Settings

    func updateSettings(_ change: (inout VaultSettings) -> Void) {
        guard let current = vault?.payload.settings else { return }
        var updated = current
        change(&updated)
        guard updated != current else { return }
        mutate { $0.settings = updated }
    }

    func changePassword(current: String, new: String) async throws {
        guard let original = vault else { return }
        let updated = try await Task.detached(priority: .userInitiated) {
            var copy = original
            try copy.changePassword(current: current, new: new)
            return copy
        }.value
        guard phase == .unlocked else { return }  // locked meanwhile: discard
        vault = updated
        try repository.write(updated.sealed())
        try repository.rewrapBackups(using: updated)
    }

    // MARK: - Clipboard

    func copy(_ value: String, label: String) {
        clipboard.copy(value, clearAfter: settings.clipboardClearSeconds)
        showToast("\(label) copied. Clears in \(settings.clipboardClearSeconds) s.")
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Import / export / backups

    func exportData() throws -> Data {
        guard let vault else { throw VaultError.io("The vault is locked.") }
        return try vault.sealed()
    }

    /// Merges records from another vault file, which may have a different master password.
    func importAndMerge(file: Data, password: String) async throws -> Int {
        let other = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.open(file: file, password: password)
        }.value
        var changed = 0
        mutate { changed = $0.merge(other.payload) }
        return changed
    }

    /// Replaces the vault with an existing vault file (first launch or restore). The current
    /// file, if any, is backed up first. The app ends up locked.
    func replaceVault(with data: Data) throws {
        lock()
        try repository.replaceVault(with: data)
        phase = .locked
    }

    // MARK: - Sync

    /// The current vault file to send to a peer.
    func syncFile() throws -> Data {
        guard let vault else { throw VaultError.io("The vault is locked.") }
        return try vault.sealed()
    }

    /// Merges a peer's copy of this vault and saves.
    func mergeFromPeer(file: Data) throws -> UnlockedVault.SyncOutcome {
        guard var working = vault else { throw VaultError.io("The vault is locked.") }
        let sibling = try working.openSibling(file: file)
        let outcome = try working.merge(sibling: sibling)
        vault = working
        try repository.write(working.sealed())
        if outcome.adoptedNewerPassword { try repository.rewrapBackups(using: working) }
        return outcome
    }

    func restore(_ backup: VaultRepository.Backup) throws {
        try replaceVault(with: repository.readBackup(backup))
    }
}
