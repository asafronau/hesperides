import Foundation
import Observation
import VaultCore

/// App-level errors (vault-level ones are `VaultError`).
public enum AppError: LocalizedError, Equatable {
    case locked
    case lockedDuringOperation
    case vaultChangedDuringUnlock
    case titleRequired

    public var errorDescription: String? {
        switch self {
        case .locked: "The vault is locked."
        case .lockedDuringOperation: "The vault was locked before this could finish. Nothing was changed."
        case .vaultChangedDuringUnlock: "The vault file changed while unlocking (a restore or replace). Try unlocking again."
        case .titleRequired: "Enter a title."
        }
    }
}

/// App-wide state: owns the unlocked vault (only while unlocked), persistence and auto-lock.
@Observable
public final class AppModel {
    public enum Phase: Equatable, Sendable {
        case needsSetup
        case locked
        case unlocked
    }

    public enum SyncSheetMode: Hashable, Identifiable, Sendable {
        case sync, addDevice
        public var id: Self { self }
    }

    public struct EditSession: Identifiable {
        public var record: Record
        public var isNew: Bool
        public var id: UUID { record.id }

        public init(record: Record, isNew: Bool) {
            self.record = record
            self.isNew = isNew
        }
    }

    /// What is on screen besides the main window. Reset as a whole when the vault locks, so a
    /// sheet added later can't be forgotten.
    public struct Presentation {
        public var editing: EditSession?
        public var showGenerator = false
        public var syncSheet: SyncSheetMode?
        /// iOS only (macOS uses the Settings window).
        public var showSettings = false
        public var toast: String?

        public init() {}

        /// True while a sheet covers the main window (alerts must then be shown by the sheet).
        public var isShowingSheet: Bool { editing != nil || showGenerator || syncSheet != nil || showSettings }
    }

    /// What `save(_:in:overwrite:)` did.
    public enum SaveOutcome: Equatable, Sendable {
        case saved
        /// Nothing changed, so nothing was written (the editor is closed).
        case unchanged
        /// The record changed elsewhere (sync, import) since editing began; nothing was
        /// written. Save again with `overwrite: true` to keep this version.
        case conflict
    }

    public private(set) var phase: Phase
    /// The decrypted vault. Non-nil only while unlocked; set to nil to lock.
    public private(set) var vault: UnlockedVault?
    public var presentation = Presentation()
    /// Set when a new record is saved, so the list can select it.
    public var lastCreatedID: UUID?
    public var alertMessage: String?

    public let repository: VaultRepository
    public let sync: SyncCoordinator
    @ObservationIgnored let clipboard: Clipboard

    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let makeKDF: @Sendable () -> KDFParameters?
    @ObservationIgnored private var lastActivity: ContinuousClock.Instant
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Incremented on every unlock, so slow operations can tell if the vault was locked
    /// (and possibly unlocked again) while they ran.
    @ObservationIgnored private var unlockGeneration = 0

    public init(dependencies: AppDependencies = .live()) {
        repository = dependencies.repository
        clipboard = Clipboard(pasteboard: dependencies.pasteboard, sleep: dependencies.sleep)
        sync = SyncCoordinator(network: dependencies.network, device: dependencies.device, sleep: dependencies.sleep)
        now = dependencies.now
        sleep = dependencies.sleep
        makeKDF = dependencies.makeKDF
        lastActivity = dependencies.now()
        phase = repository.vaultExists ? .locked : .needsSetup
        sync.attach(self)
        clipboard.clearExpired()
    }

    public var payload: VaultPayload? { vault?.payload }
    public var settings: VaultSettings { vault?.payload.settings ?? VaultSettings() }
    public var isReadOnly: Bool { vault?.isReadOnly ?? false }

    private func requireVault() throws -> UnlockedVault {
        guard let vault else { throw AppError.locked }
        return vault
    }

    // MARK: - Create / unlock / lock

    public func createVault(password: String) async throws {
        let kdf = makeKDF()
        let vault = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.create(password: password, kdf: kdf)
        }.value
        try repository.write(vault.sealed())
        didUnlock(vault)
    }

    public func unlock(password: String) async throws {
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

    public func lock() {
        guard phase == .unlocked else { return }
        sync.reset()
        presentation = Presentation()
        alertMessage = nil
        lastCreatedID = nil
        vault = nil
        clipboard.clearIfOurs()
        lockTask?.cancel()
        lockTask = nil
        phase = .locked
    }

    // MARK: - Auto-lock

    /// Called on user input inside the app (and while typing in editors).
    public func noteActivity() {
        lastActivity = now()
    }

    /// How often inactivity is checked while unlocked.
    public static let inactivityCheckInterval: Duration = .seconds(5)

    private func startLockTimer() {
        lockTask?.cancel()
        let sleep = sleep
        // Main-actor work also runs while a menu is open (the main queue is served in the
        // run loop's common modes), so the check keeps running then too.
        lockTask = Task { [weak self] in
            while true {
                do { try await sleep(Self.inactivityCheckInterval) } catch { return }
                guard let self else { return }
                self.checkInactivity()
            }
        }
    }

    /// Locks if there was no activity for the auto-lock interval. Runs every few seconds and
    /// whenever the app comes back to the front.
    public func checkInactivity() {
        guard phase == .unlocked else { return }
        if now() - lastActivity >= .seconds(settings.autoLockSeconds) {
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

    /// Applies `change` and saves, unless it changed nothing: a no-op would still rotate the
    /// backups and push real history out.
    private func mutateOrThrow<T>(_ change: (inout VaultPayload) -> T) throws -> T {
        var updated = try requireVault()
        let result = try updated.update(change)
        if updated.payload != vault?.payload { try commit(updated) }
        return result
    }

    // MARK: - Records

    public func newRecord(template: RecordTemplate) {
        guard !isReadOnly else { return }
        presentation.editing = EditSession(record: Record(template: template, title: ""), isNew: true)
    }

    public func edit(_ record: Record) {
        guard !isReadOnly else { return }
        presentation.editing = EditSession(record: record, isNew: false)
    }

    /// True if the record changed (sync, import) since the edit session started.
    public func changedSinceEditing(_ session: EditSession) -> Bool {
        guard !session.isNew else { return false }
        return payload?.record(session.record.id) != session.record
    }

    /// Saves the editor's draft (normalized first) and closes the editor. An unchanged draft
    /// is not written: that would bump `modifiedAt` and could beat a real edit made on another
    /// device. If saving fails the error is thrown and the editor stays open, draft intact.
    @discardableResult
    public func save(_ draft: Record, in session: EditSession, overwrite: Bool = false) throws -> SaveOutcome {
        let record = draft.normalizedForSave()
        guard !record.title.isEmpty else { throw AppError.titleRequired }
        if !session.isNew {
            if record == session.record.normalizedForSave() {
                presentation.editing = nil
                return .unchanged
            }
            if !overwrite, changedSinceEditing(session) { return .conflict }
        }
        try mutateOrThrow { $0.upsert(record) }
        presentation.editing = nil
        if session.isNew { lastCreatedID = record.id }
        return .saved
    }

    public func toggleFavorite(_ id: UUID) {
        guard var record = payload?.record(id) else { return }
        record.favorite.toggle()
        mutate { $0.upsert(record) }
    }

    public func trash(_ id: UUID) { mutate { $0.trash(id) } }
    public func restore(_ id: UUID) { mutate { $0.restore(id) } }
    public func purge(_ id: UUID) { mutate { $0.purge(id) } }

    public func emptyTrash() {
        mutate { payload in
            for record in payload.trashedRecords { payload.purge(record.id) }
        }
    }

    // MARK: - Settings

    public func updateSettings(_ change: (inout VaultSettings) -> Void) {
        guard let current = vault?.payload.settings, !isReadOnly else { return }
        var updated = current
        change(&updated)
        guard updated != current else { return }
        mutate { $0.settings = updated }
    }

    /// Changes the master password and rotates the vault key (DESIGN.md §4). Argon2 runs off
    /// the main actor; the result is applied to the *live* vault afterwards, so edits made
    /// meanwhile are kept.
    public func changePassword(current: String, new: String) async throws {
        let snapshot = try requireVault()
        let generation = unlockGeneration
        let kdf = makeKDF()
        let credentials = try await Task.detached(priority: .userInitiated) {
            try snapshot.makeNewCredentials(current: current, new: new, kdf: kdf)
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

    /// Clears a secret this app left on the clipboard past its expiry (the app may have been
    /// killed before it could). Call when the app becomes active.
    public func clearExpiredClipboard() {
        clipboard.clearExpired()
    }

    public func copy(_ value: String, label: String) {
        clipboard.copy(value, clearAfter: settings.clipboardClearSeconds)
        showToast("\(label) copied. Clears in \(settings.clipboardClearSeconds) s.")
    }

    public func showToast(_ message: String) {
        presentation.toast = message
        toastTask?.cancel()
        let sleep = sleep
        toastTask = Task { [weak self] in
            try? await sleep(.seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.presentation.toast = nil
        }
    }

    // MARK: - Files: export, import, sync, backups

    /// The current vault as an encrypted file (for export or a sync peer).
    public func sealedVault() throws -> Data {
        try requireVault().sealed()
    }

    /// Merges records from another vault file, which may have a different master password.
    /// Returns the number of records added or updated.
    public func importAndMerge(file: Data, password: String) async throws -> Int {
        let generation = unlockGeneration
        let other = try await Task.detached(priority: .userInitiated) {
            try UnlockedVault.open(file: file, password: password)
        }.value
        guard phase == .unlocked, unlockGeneration == generation else { throw AppError.lockedDuringOperation }
        return try mutateOrThrow { $0.merge(other.payload) }
    }

    /// Merges a peer's copy of this vault and saves. Returns the number of records added or updated.
    public func mergeFromPeer(file: Data) throws -> Int {
        var updated = try requireVault()
        let changed = try updated.merge(sibling: updated.openSibling(file: file))
        if changed > 0 { try commit(updated) }
        return changed
    }

    /// Replaces the vault with an existing vault file (first launch, pairing or restore). The
    /// current file, if any, is kept as a "replaced vault" backup. The app ends up locked
    /// (also when it was in `needsSetup`, which `lock()` alone wouldn't change).
    public func replaceVault(with data: Data) throws {
        try VaultRepository.validateReplacement(data)  // a bad file changes nothing, not even the lock state
        lock()
        try repository.replaceVault(with: data)
        phase = .locked
    }

    public func restore(_ backup: VaultRepository.Backup) throws {
        try replaceVault(with: repository.readBackup(backup))
    }
}
