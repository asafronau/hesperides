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
    /// The Sync sheet, opened on the given tab.
    var syncSheet: SyncView.Mode?
    /// iOS only (macOS uses the Settings window).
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
    /// Incremented on every unlock, so slow operations can tell if the vault was locked
    /// (and possibly unlocked again) while they ran.
    @ObservationIgnored private var unlockGeneration = 0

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

    private func requireVault() throws -> UnlockedVault {
        guard let vault else { throw VaultError.io("The vault is locked.") }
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
        didUnlock(vault)
    }

    private func didUnlock(_ vault: UnlockedVault) {
        self.vault = vault
        unlockGeneration += 1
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
        syncSheet = nil
        showSettings = false
        toast = nil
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

    private func save() {
        guard let vault, !vault.isReadOnly else { return }
        do {
            try repository.write(vault.sealed())
        } catch {
            alertMessage = "Could not save: \(error.localizedDescription)"
        }
    }

    /// Applies a change to the payload and saves. Returns false if nothing could be changed
    /// (locked or read-only).
    @discardableResult
    private func mutate(_ change: (inout VaultPayload) -> Void) -> Bool {
        guard vault != nil, !isReadOnly else { return false }
        change(&vault!.payload)
        save()
        return true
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

    /// Changes the master password and rotates the vault key (DESIGN.md §4). Argon2 runs off
    /// the main actor; the result is applied to the *live* vault afterwards, so edits made
    /// meanwhile are kept.
    func changePassword(current: String, new: String) async throws {
        let snapshot = try requireVault()
        let generation = unlockGeneration
        let credentials = try await Task.detached(priority: .userInitiated) {
            try snapshot.makeNewCredentials(current: current, new: new)
        }.value
        guard phase == .unlocked, unlockGeneration == generation, var updated = vault else {
            throw VaultError.io("The vault was locked before the password could be changed. Nothing was changed.")
        }
        let previous = updated
        updated.adopt(credentials)
        // Backups first: if the app dies between the two steps, the vault still opens with the
        // old password and the backups with the new one; nothing is lost.
        repository.reencryptBackups(for: updated, previous: previous)
        try repository.write(updated.sealed(), backupCurrent: false)
        vault = updated
        sync.reset()  // the sync key changed with the vault key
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

    // MARK: - Files: export, import, sync, backups

    /// The current vault as an encrypted file (for export or a sync peer).
    func sealedVault() throws -> Data {
        try requireVault().sealed()
    }

    /// Merges records from another vault file, which may have a different master password.
    func importAndMerge(file: Data, password: String) async throws -> Int {
        let other = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.open(file: file, password: password)
        }.value
        var changed = 0
        guard mutate({ changed = $0.merge(other.payload) }) else {
            throw VaultError.io("The vault is locked or read-only. Nothing was imported.")
        }
        return changed
    }

    /// Merges a peer's copy of this vault and saves. Memory is updated only once the merged
    /// vault is on disk. Returns the number of records added or updated.
    func mergeFromPeer(file: Data) throws -> Int {
        var working = try requireVault()
        let changed = try working.merge(sibling: working.openSibling(file: file))
        if changed > 0 { try repository.write(working.sealed()) }
        vault = working
        return changed
    }

    /// Replaces the vault with an existing vault file (first launch, pairing or restore). The
    /// current file, if any, is backed up first. The app ends up locked.
    func replaceVault(with data: Data) throws {
        lock()
        try repository.replaceVault(with: data)
        phase = .locked
    }

    func restore(_ backup: VaultRepository.Backup) throws {
        try replaceVault(with: repository.readBackup(backup))
    }
}
