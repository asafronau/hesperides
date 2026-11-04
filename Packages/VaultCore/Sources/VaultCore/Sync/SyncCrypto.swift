import CryptoKit
import Foundation

/// Key derivation for local-network sync (DESIGN.md §10).
public enum SyncCrypto {
    /// PSK for syncing devices that hold the same vault: HKDF-SHA256(vault key, salt = vault ID, info).
    static func syncKey(vaultKey: SymmetricKey, vaultID: UUID) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: vaultKey,
            salt: Data(vaultID.uuidString.utf8),
            info: Data("hesperides:sync:v1".utf8),
            outputByteCount: 32
        )
    }

    /// PSK for first-time pairing, derived from the short code shown on the existing device.
    /// The code is low-entropy; that is acceptable because pairing only hands over the vault
    /// file, which is still protected by the master password (and the session is single-use).
    public static func pairingKey(code: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
            salt: Data("hesperides:pair:v1".utf8),
            info: Data(),
            outputByteCount: 32
        )
    }

    /// Opaque tag published in Bonjour so devices recognise peers with the same vault without
    /// revealing the vault ID. Constant per vault.
    public static func advertisementTag(syncKey: SymmetricKey) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("hesperides:advert:v1".utf8), using: syncKey)
        return Data(mac).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// A random 6-digit pairing code.
    public static func makePairingCode(random: some RandomSource = SystemRandomSource()) -> String {
        // Rejection sampling over 20 bits avoids modulo bias.
        while true {
            let bytes = random.bytes(count: 3)
            let value = (Int(bytes[0]) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])) & 0xFFFFF
            if value < 1_000_000 { return String(format: "%06d", value) }
        }
    }
}
