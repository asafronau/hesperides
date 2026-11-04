import CryptoKit
import Foundation

/// An open vault: header, vault key and decrypted payload, held in memory only while unlocked.
/// Dropping the value is how the app locks.
public struct UnlockedVault: Sendable {
    public private(set) var header: VaultHeader
    private var vaultKey: SymmetricKey
    /// The decrypted contents. Change them with `update(_:)`, which refuses read-only vaults.
    public internal(set) var payload: VaultPayload
    /// True when the payload's schema is newer than this app understands (VAULT_FORMAT.md §5).
    public let isReadOnly: Bool

    public var vaultID: UUID { header.vaultID }

    // MARK: Create / open

    /// Creates a new empty vault. Runs Argon2id: call off the main thread.
    public static func create(
        password: String,
        kdf: KDFParameters? = nil,
        random: some RandomSource = SystemRandomSource()
    ) throws(VaultError) -> UnlockedVault {
        let vaultID = UUID()
        let credentials = try Credentials.make(password: password, vaultID: vaultID, kdf: kdf, random: random)
        return UnlockedVault(header: credentials.header, vaultKey: credentials.vaultKey,
                             payload: VaultPayload(vaultID: vaultID), isReadOnly: false)
    }

    /// Opens a vault file with the master password. Runs Argon2id: call off the main thread.
    public static func open(file: Data, password: String) throws(VaultError) -> UnlockedVault {
        let parsed = try VaultFile.parse(file)
        try parsed.header.kdf.validate()
        let kek = try VaultFile.deriveKEK(password: password, parameters: parsed.header.kdf)
        let vaultKey = try VaultFile.unwrap(parsed.header.keyWrap, kek: kek, vaultID: parsed.header.vaultID)
        return try open(parsed: parsed, vaultKey: vaultKey)
    }

    private static func open(parsed: VaultFile.Parsed, vaultKey: SymmetricKey) throws(VaultError) -> UnlockedVault {
        let json = try VaultFile.open(parsed, vaultKey: vaultKey)
        let payload = try VaultPayload.decode(json)
        guard payload.vaultID == parsed.header.vaultID else { throw .vaultIDMismatch }
        return UnlockedVault(
            header: parsed.header,
            vaultKey: vaultKey,
            payload: payload,
            isReadOnly: payload.schemaVersion > VaultPayload.currentSchemaVersion
        )
    }

    // MARK: Edit / save

    /// Applies a change to the payload. Throws `.readOnly` for vaults from a newer app version.
    public mutating func update<T>(_ change: (inout VaultPayload) throws -> T) throws -> T {
        guard !isReadOnly else { throw VaultError.readOnly }
        return try change(&payload)
    }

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

    /// A new header and vault key, prepared off the main thread and applied with `adopt(_:)`.
    public struct Credentials: Sendable {
        let header: VaultHeader
        let vaultKey: SymmetricKey

        static func make(password: String, vaultID: UUID, kdf: KDFParameters?, random: some RandomSource) throws(VaultError) -> Credentials {
            let kdf = kdf ?? .makeDefault(random: random)
            try kdf.validate()  // never create a vault that could not be opened again
            let vaultKey = SymmetricKey(data: random.bytes(count: VaultFile.keyLength))
            let kek = try VaultFile.deriveKEK(password: password, parameters: kdf)
            let wrap = VaultFile.wrap(vaultKey: vaultKey, kek: kek, vaultID: vaultID, nonce: random.bytes(count: VaultFile.nonceLength))
            return Credentials(header: VaultHeader(vaultID: vaultID, kdf: kdf, keyWrap: wrap), vaultKey: vaultKey)
        }
    }

    /// Checks a password against this vault's header. Runs Argon2id.
    public func verify(password: String) -> Bool {
        guard let kek = try? VaultFile.deriveKEK(password: password, parameters: header.kdf),
              let key = try? VaultFile.unwrap(header.keyWrap, kek: kek, vaultID: header.vaultID)
        else { return false }
        return key == vaultKey
    }

    /// Verifies `current` and prepares credentials for `new`: a new salt and KEK **and a new
    /// random vault key**, so copies of the vault opened with the old password (old backups,
    /// exports, paired devices) cannot read anything saved afterwards (VAULT_FORMAT.md §6).
    /// Runs Argon2id twice; does not modify the vault.
    public func makeNewCredentials(
        current: String,
        new: String,
        kdf: KDFParameters? = nil,
        random: some RandomSource = SystemRandomSource()
    ) throws(VaultError) -> Credentials {
        guard !isReadOnly else { throw .readOnly }
        guard verify(password: current) else { throw .wrongPasswordOrCorrupted }
        return try Credentials.make(password: new, vaultID: vaultID, kdf: kdf, random: random)
    }

    /// Switches to new credentials. Keep a copy of the vault from before the call if older
    /// files (backups) need to be re-encrypted with `reencrypt(file:previous:)`.
    public mutating func adopt(_ credentials: Credentials) {
        precondition(credentials.header.vaultID == vaultID, "Credentials belong to another vault")
        header = credentials.header
        vaultKey = credentials.vaultKey
    }

    /// `makeNewCredentials` + `adopt` in one step (tests). The app persists a change with
    /// `VaultRepository.commitPasswordChange(from:to:)`, which also handles the backups.
    mutating func changePassword(
        current: String,
        new: String,
        kdf: KDFParameters? = nil,
        random: some RandomSource = SystemRandomSource()
    ) throws(VaultError) {
        adopt(try makeNewCredentials(current: current, new: new, kdf: kdf, random: random))
    }

    /// Re-encrypts another file of this vault (e.g. a backup) for the current header and key.
    /// The file may be sealed with the current key or with `previous`'s key (before a password
    /// change). The payload is carried over byte for byte.
    public func reencrypt(file: Data, previous: UnlockedVault? = nil, random: some RandomSource = SystemRandomSource()) throws(VaultError) -> Data {
        let parsed = try VaultFile.parse(file)
        guard parsed.header.vaultID == vaultID else { throw .vaultIDMismatch }
        let json: Data
        if let current = try? VaultFile.open(parsed, vaultKey: vaultKey) {
            json = current
        } else if let previous, previous.vaultID == vaultID {
            json = try VaultFile.open(parsed, vaultKey: previous.vaultKey)
        } else {
            throw .payloadCorrupted
        }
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
    /// Pre-shared key for syncing with other devices that hold this vault (DESIGN.md §10).
    /// Changes whenever the master password changes, because the vault key does.
    public var syncKey: SymmetricKey { SyncCrypto.syncKey(vaultKey: vaultKey, vaultID: vaultID) }

    /// Opens another copy of this same vault (from a synced device) with the vault key held in
    /// memory. Only devices with the same vault key — hence the same master password — can
    /// produce a file this accepts.
    public func openSibling(file: Data) throws(VaultError) -> UnlockedVault {
        let parsed = try VaultFile.parse(file)
        guard parsed.header.vaultID == vaultID else { throw .vaultIDMismatch }
        return try Self.open(parsed: parsed, vaultKey: vaultKey)
    }

    /// Merges a sibling's records into this vault (DESIGN.md §10). The header is never taken
    /// from the sibling. Returns the number of records added or updated.
    public mutating func merge(sibling other: UnlockedVault) throws(VaultError) -> Int {
        guard other.vaultID == vaultID else { throw .vaultIDMismatch }
        do {
            return try update { $0.merge(other.payload) }
        } catch {
            throw .readOnly
        }
    }
}
