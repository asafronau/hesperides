import Foundation
import Observation
import VaultCore

/// App-level errors (vault-level ones are `VaultError`).
enum AppError: LocalizedError {
    case locked
    case lockedDuringOperation
    case vaultChangedDuringUnlock

    var errorDescription: String? {
        switch self {
        case .locked: "The vault is locked."
        case .lockedDuringOperation: "The vault was locked before this could finish. Nothing was changed."
        case .vaultChangedDuringUnlock: "The vault file changed while unlocking (a restore or replace). Try unlocking again."
        }
    }
}

/// App-wide state: owns the unlocked vault (only while unlocked), persistence and auto-lock.
@Observable
final class AppModel {
    enum Phase {
        case needsSetup
        case locked
        case unlocked
    }

    enum SyncSheetMode: Hashable, Identifiable {
        case sync, addDevice
        var id: Self { self }
    }

    struct EditSession: Identifiable {
        var record: Record
        var isNew: Bool
        var id: UUID { record.id }
    }

    /// What is on screen besides the main window. Reset as a whole when the vault locks, so a
    /// sheet added later can't be forgotten.
    struct Presentation {
        var editing: EditSession?
        var showGenerator = false
        var syncSheet: SyncSheetMode?
        /// iOS only (macOS uses the Settings window).
        var showSettings = false
        var toast: String?
    }

    private(set) var phase: Phase
    /// The decrypted vault. Non-nil only while unlocked; set to nil to lock.
    private(set) var vault: UnlockedVault?
    var presentation = Presentation()
    /// Set when a new record is saved, so the list can select it.
    var lastCreatedID: UUID?
    var alertMessage: String?

    let repository: VaultRepository
    let clipboard = Clipboard()
    let sync = SyncCoordinator()

    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var lockTimer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Incremented on every unlock, so slow operations can tell if the vault was locked
    /// (and possibly unlocked again) while they ran.
    @ObservationIgnored private var unlockGeneration = 0

    init(repository: VaultRepository = VaultRepository(directory: VaultRepository.defaultDirectory)) {
        self.repository = repository
        phase = repository.vaultExists ? .locked : .needsSetup
        sync.attach(self)
    }

    var payload: VaultPayload? { vault?.payload }
    var settings: VaultSettings { vault?.payload.settings ?? VaultSettings() }
    var isReadOnly: Bool { vault?.isReadOnly ?? false }

    private func requireVault() throws -> UnlockedVault {
        guard let vault else { throw AppError.locked }
        return vault
    }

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
        // A restore or replace may have landed while Argon2 ran; don't resurrect the old file.
        guard (try? repository.readVault()) == file else { throw AppError.vaultChangedDuringUnlock }
        didUnlock(vault)
    }

    private func didUnlock(_ opened: UnlockedVault) {
        repository.finishPendingReencryption(using: opened)
        vault = opened
        unlockGeneration += 1
        phase = .unlocked
        if !opened.isReadOnly, opened.payload.records.contains(where: { $0.permanentDeletionDate.map { $0 <= .now } ?? false }) {
            mutate { $0.purgeExpiredTrash() }
        }
        noteActivity()
        startLockTimer()
    }

    func lock() {
        guard phase == .unlocked else { return }
        sync.reset()
        presentation = Presentation()
        vault = nil
        clipboard.clearIfOurs()
        lockTimer?.invalidate()
        lockTimer = nil
        phase = .locked
    }

    // MARK: - Auto-lock

    /// Called on user input inside the app (and while typing in editors).
    func noteActivity() {
        lastActivity = Date()
    }

    private func startLockTimer() {
        lockTimer?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInactivity() }
        }
        // `.common` keeps it firing while a menu is open (event-tracking run loop mode).
        RunLoop.main.add(timer, forMode: .common)
        lockTimer = timer
    }

    func checkInactivity(now: Date = Date()) {
        guard phase == .unlocked else { return }
        if now.timeIntervalSince(lastActivity) >= TimeInterval(settings.autoLockSeconds) {
            lock()
        }
    }

    // MARK: - Persistence

    /// Writes `updated` to disk and only then makes it the current vault, so memory and disk
    /// never disagree.
    private func commit(_ updated: UnlockedVault) throws {
        try repository.write(updated.sealed())
        vault = updated
    }

    /// Applies a change to the payload and saves; failures are shown as an alert and leave
    /// the vault as it was. Returns false if nothing was saved (locked, read-only, error).
    @discardableResult
    private func mutate(_ change: (inout VaultPayload) -> Void) -> Bool {
        do {
            try mutateOrThrow(change)
            return true
        } catch {
            alertMessage = "Could not save: \(error.localizedDescription)"
            return false
        }
    }

    private func mutateOrThrow<T>(_ change: (inout VaultPayload) -> T) throws -> T {
        var updated = try requireVault()
        let result = try updated.update(change)
        try commit(updated)
        return result
    }

    // MARK: - Records

    func newRecord(template: RecordTemplate) {
        guard !isReadOnly else { return }
        presentation.editing = EditSession(record: Record(template: template, title: ""), isNew: true)
    }

    func edit(_ record: Record) {
        guard !isReadOnly else { return }
        presentation.editing = EditSession(record: record, isNew: false)
    }

    /// True if the record changed (sync, import) since the edit session started.
    func changedSinceEditing(_ session: EditSession) -> Bool {
        guard !session.isNew else { return false }
        return payload?.record(session.record.id) != session.record
    }

    func saveRecord(_ record: Record, from session: EditSession) {
        guard mutate({ $0.upsert(record) }) else { return }
        presentation.editing = nil
        if session.isNew { lastCreatedID = record.id }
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
        guard let current = vault?.payload.settings, !isReadOnly else { return }
        var updated = current
        change(&updated)
        guard updated != current else { return }
        mutate { $0.settings = updated }
    }

    /// Changes the master password and rotates the vault key (DESIGN.md §4). Argon2 runs off
    /// the main actor; the result is applied to the *live* vault afterwards, so edits made
    /// meanwhile are kept.
    func changePassword(current: String, new: String) async throws {
        let snapshot = try requireVault()
        let generation = unlockGeneration
        let credentials = try await Task.detached(priority: .userInitiated) {
            try snapshot.makeNewCredentials(current: current, new: new)
        }.value
        guard phase == .unlocked, unlockGeneration == generation, let previous = vault else {
            throw AppError.lockedDuringOperation
        }
        var updated = previous
        updated.adopt(credentials)
        try repository.commitPasswordChange(from: previous, to: updated)
        vault = updated
        sync.reset()  // the sync key changed with the vault key
    }

    // MARK: - Clipboard

    func copy(_ value: String, label: String) {
        clipboard.copy(value, clearAfter: settings.clipboardClearSeconds)
        showToast("\(label) copied. Clears in \(settings.clipboardClearSeconds) s.")
    }

    func showToast(_ message: String) {
        presentation.toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.presentation.toast = nil
        }
    }

    // MARK: - Files: export, import, sync, backups

    /// The current vault as an encrypted file (for export or a sync peer).
    func sealedVault() throws -> Data {
        try requireVault().sealed()
    }

    /// Merges records from another vault file, which may have a different master password.
    /// Returns the number of records added or updated.
    func importAndMerge(file: Data, password: String) async throws -> Int {
        let generation = unlockGeneration
        let other = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.open(file: file, password: password)
        }.value
        guard phase == .unlocked, unlockGeneration == generation else { throw AppError.lockedDuringOperation }
        return try mutateOrThrow { $0.merge(other.payload) }
    }

    /// Merges a peer's copy of this vault and saves. Returns the number of records added or updated.
    func mergeFromPeer(file: Data) throws -> Int {
        var updated = try requireVault()
        let changed = try updated.merge(sibling: updated.openSibling(file: file))
        if changed > 0 { try commit(updated) }
        return changed
    }

    /// Replaces the vault with an existing vault file (first launch, pairing or restore). The
    /// current file, if any, is kept as a "replaced vault" backup. The app ends up locked
    /// (also when it was in `needsSetup`, which `lock()` alone wouldn't change).
    func replaceVault(with data: Data) throws {
        lock()
        try repository.replaceVault(with: data)
        phase = .locked
    }

    func restore(_ backup: VaultRepository.Backup) throws {
        try replaceVault(with: repository.readBackup(backup))
    }
}
