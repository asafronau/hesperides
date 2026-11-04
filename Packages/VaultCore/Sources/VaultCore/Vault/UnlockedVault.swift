import CryptoKit
import Foundation

/// An open vault: header, vault key and decrypted payload, held in memory only while unlocked.
/// Dropping the value is how the app locks.
public struct UnlockedVault: Sendable {
    public private(set) var header: VaultHeader
    private var vaultKey: SymmetricKey
    public var payload: VaultPayload
    /// True when the payload's schema is newer than this app understands (VAULT_FORMAT.md §5).
    public let isReadOnly: Bool

    public var vaultID: UUID { header.vaultId }

    // MARK: Create / open

    /// Creates a new empty vault. Runs Argon2id: call off the main thread.
    public static func create(
        password: String,
        kdf: KDFParameters? = nil,
        random: some RandomSource = SystemRandomSource()
    ) throws(VaultError) -> UnlockedVault {
        let vaultID = UUID()
        let kdf = kdf ?? .makeDefault(random: random)
        let vaultKey = SymmetricKey(data: random.bytes(count: 32))
        let kek = try VaultFile.deriveKEK(password: password, parameters: kdf)
        let wrap = VaultFile.wrap(vaultKey: vaultKey, kek: kek, vaultId: vaultID, nonce: random.bytes(count: VaultFile.nonceLength))
        let header = VaultHeader(vaultId: vaultID, kdf: kdf, keyWrap: wrap)
        return UnlockedVault(header: header, vaultKey: vaultKey, payload: VaultPayload(vaultID: vaultID), isReadOnly: false)
    }

    /// Opens a vault file with the master password. Runs Argon2id: call off the main thread.
    public static func open(file: Data, password: String) throws(VaultError) -> UnlockedVault {
        let parsed = try VaultFile.parse(file)
        try parsed.header.kdf.validate()
        let kek = try VaultFile.deriveKEK(password: password, parameters: parsed.header.kdf)
        let vaultKey = try VaultFile.unwrap(parsed.header.keyWrap, kek: kek, vaultId: parsed.header.vaultId)
        return try open(parsed: parsed, vaultKey: vaultKey)
    }

    private static func open(parsed: VaultFile.Parsed, vaultKey: SymmetricKey) throws(VaultError) -> UnlockedVault {
        let json = try VaultFile.open(parsed, vaultKey: vaultKey)
        let payload = try VaultPayload.decode(json)
        guard payload.vaultID == parsed.header.vaultId else { throw .vaultIDMismatch }
        return UnlockedVault(
            header: parsed.header,
            vaultKey: vaultKey,
            payload: payload,
            isReadOnly: payload.schemaVersion > VaultPayload.currentSchemaVersion
        )
    }

    /// Reads only the header (no password needed), e.g. to show which vault a file belongs to.
    public static func peekHeader(file: Data) throws(VaultError) -> VaultHeader {
        try VaultFile.parse(file).header
    }

    // MARK: Save

    /// The complete encrypted file for the current state, with a fresh payload nonce.
    public func sealed(random: some RandomSource = SystemRandomSource()) throws(VaultError) -> Data {
        guard !isReadOnly else { throw .readOnly }
        return VaultFile.seal(
            payloadJSON: payload.encoded(),
            vaultKey: vaultKey,
            headerBytes: VaultFile.headerBytes(for: header),
            nonce: random.bytes(count: VaultFile.nonceLength)
        )
    }

    // MARK: Master password

    /// Checks a password against this vault's header. Runs Argon2id.
    public func verify(password: String) -> Bool {
        guard let kek = try? VaultFile.deriveKEK(password: password, parameters: header.kdf),
              let key = try? VaultFile.unwrap(header.keyWrap, kek: kek, vaultId: header.vaultId)
        else { return false }
        return key == vaultKey
    }

    /// Changes the master password: new salt and KEK, same vault key re-wrapped (VAULT_FORMAT.md §6).
    /// Runs Argon2id twice. The caller must save afterwards and re-wrap backups.
    public mutating func changePassword(
        current: String,
        new: String,
        kdf: KDFParameters? = nil,
        random: some RandomSource = SystemRandomSource()
    ) throws(VaultError) {
        guard !isReadOnly else { throw .readOnly }
        guard verify(password: current) else { throw .wrongPasswordOrCorrupted }
        let kdf = kdf ?? .makeDefault(random: random)
        let kek = try VaultFile.deriveKEK(password: new, parameters: kdf)
        let wrap = VaultFile.wrap(vaultKey: vaultKey, kek: kek, vaultId: header.vaultId, nonce: random.bytes(count: VaultFile.nonceLength))
        header = VaultHeader(vaultId: header.vaultId, kdf: kdf, keyWrap: wrap)
        payload.masterPasswordChangedAt = .nowMilliseconds()
    }

    /// Re-encrypts another file of this same vault (e.g. a backup) under the current header,
    /// so it opens with the current master password. The payload is carried over byte for byte.
    public func rewrap(file: Data, random: some RandomSource = SystemRandomSource()) throws(VaultError) -> Data {
        let parsed = try VaultFile.parse(file)
        guard parsed.header.vaultId == header.vaultId else { throw .vaultIDMismatch }
        let json = try VaultFile.open(parsed, vaultKey: vaultKey)
        return VaultFile.seal(
            payloadJSON: json,
            vaultKey: vaultKey,
            headerBytes: VaultFile.headerBytes(for: header),
            nonce: random.bytes(count: VaultFile.nonceLength)
        )
    }
}

// MARK: - Sync

extension UnlockedVault {
    public struct SyncOutcome: Equatable, Sendable {
        /// Records added or updated locally.
        public var recordsChanged: Int
        /// True if the other device's master password was newer and its header was adopted.
        public var adoptedNewerPassword: Bool
    }

    /// Pre-shared key for syncing with other devices that hold this vault (DESIGN.md §10).
    public var syncKey: SymmetricKey { SyncCrypto.syncKey(vaultKey: vaultKey, vaultID: vaultID) }

    /// Opens another copy of this same vault (e.g. from a synced device) with the vault key
    /// held in memory, whatever master password that copy's header uses.
    public func openSibling(file: Data) throws(VaultError) -> UnlockedVault {
        let parsed = try VaultFile.parse(file)
        guard parsed.header.vaultId == vaultID else { throw .vaultIDMismatch }
        try parsed.header.kdf.validate()
        return try Self.open(parsed: parsed, vaultKey: vaultKey)
    }

    /// Merges a sibling copy into this one: records per DESIGN.md §10, and the header of
    /// whichever copy had its master password changed most recently.
    public mutating func merge(sibling other: UnlockedVault) throws(VaultError) -> SyncOutcome {
        guard !isReadOnly else { throw .readOnly }
        guard other.vaultID == vaultID else { throw .vaultIDMismatch }
        let changed = payload.merge(other.payload)
        var adopted = false
        if let theirs = other.payload.masterPasswordChangedAt,
           theirs > (payload.masterPasswordChangedAt ?? .distantPast) {
            header = other.header
            payload.masterPasswordChangedAt = theirs
            adopted = true
        }
        return SyncOutcome(recordsChanged: changed, adoptedNewerPassword: adopted)
    }
}
