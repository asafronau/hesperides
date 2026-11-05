import Foundation

public enum VaultError: Error, Equatable, Sendable {
    /// Not a Hesperides vault (bad magic or truncated).
    case notAVault
    case unsupportedFormatVersion(UInt16)
    case malformedHeader
    case unsupportedKDF
    case kdfParametersTooWeak
    case kdfParametersTooLarge
    case keyDerivationFailed(Int)
    /// Wrong master password, or the header was altered. Deliberately one case (VAULT_FORMAT.md §3).
    case wrongPasswordOrCorrupted
    /// The key unwrapped, but the payload failed authentication or could not be parsed.
    case payloadCorrupted
    case vaultIDMismatch
    case readOnly
    /// The vault on disk is no longer the one that was opened (another copy of the app
    /// changed its password or replaced it); saving would undo that.
    case changedOnDisk
    case io(String)
}

extension VaultError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAVault: "This file is not a Hesperides vault."
        case .unsupportedFormatVersion(let v): "This vault uses format version \(v), which this app does not support. Please update the app."
        case .malformedHeader: "The vault header is damaged."
        case .unsupportedKDF: "The vault uses an unsupported key derivation function."
        case .kdfParametersTooWeak: "The vault's key derivation settings are weaker than allowed. The file may have been tampered with."
        case .kdfParametersTooLarge: "The vault's key derivation settings exceed what this device can handle."
        case .keyDerivationFailed(let code): "Key derivation failed (Argon2 error \(code))."
        case .wrongPasswordOrCorrupted: "Wrong master password."
        case .payloadCorrupted: "The vault contents are damaged."
        case .vaultIDMismatch: "The vault contents do not match its header."
        case .readOnly: "This vault was created by a newer version of the app and is open read-only."
        case .changedOnDisk: "The vault was changed by another copy of Hesperides (for example, its password was changed). Lock and unlock it to continue; your last change was not saved."
        case .io(let message): message
        }
    }
}
