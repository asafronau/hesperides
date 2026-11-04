import CryptoKit
import Foundation

public struct KeyWrap: Codable, Equatable, Sendable {
    public var alg: String
    public var nonce: Data
    public var ciphertext: Data
}

/// Plaintext (but authenticated) header. See VAULT_FORMAT.md §2.
public struct VaultHeader: Codable, Equatable, Sendable {
    public var vaultId: UUID
    public var kdf: KDFParameters
    public var keyWrap: KeyWrap
}

/// Low-level codec for the v1 binary layout (VAULT_FORMAT.md §1, §3, §4).
/// Every function is deterministic given its inputs; randomness is supplied by callers.
public enum VaultFile {
    static let magic = Data("HSPD".utf8)
    static let formatVersion: UInt16 = 1
    static let prefixLength = 10  // magic(4) + version(2) + header length(4)
    static let nonceLength = 12
    static let tagLength = 16
    static let paddingBlock = 1024
    static let keyWrapAlgorithm = "A256GCM"

    struct Parsed {
        /// Bytes [0, 10+H): the payload's AAD.
        var headerBytes: Data
        var header: VaultHeader
        var nonce: Data
        var ciphertext: Data
        var tag: Data
    }

    // MARK: Parsing / layout

    static func parse(_ file: Data) throws(VaultError) -> Parsed {
        let file = Data(file)  // rebase indices to 0
        guard file.count >= prefixLength, file.prefix(4) == magic else { throw .notAVault }
        let version = UInt16(file[4]) << 8 | UInt16(file[5])
        guard version == formatVersion else { throw .unsupportedFormatVersion(version) }
        let headerLength = Int(file[6]) << 24 | Int(file[7]) << 16 | Int(file[8]) << 8 | Int(file[9])
        let headerEnd = prefixLength + headerLength
        guard headerLength > 0, file.count >= headerEnd + nonceLength + tagLength else { throw .notAVault }

        let header: VaultHeader
        do {
            header = try JSONDecoder().decode(VaultHeader.self, from: file.subdata(in: prefixLength..<headerEnd))
        } catch {
            throw .malformedHeader
        }
        guard header.keyWrap.alg == keyWrapAlgorithm,
              header.keyWrap.nonce.count == nonceLength,
              header.keyWrap.ciphertext.count == 32 + tagLength
        else { throw .malformedHeader }

        let nonceEnd = headerEnd + nonceLength
        return Parsed(
            headerBytes: file.subdata(in: 0..<headerEnd),
            header: header,
            nonce: file.subdata(in: headerEnd..<nonceEnd),
            ciphertext: file.subdata(in: nonceEnd..<(file.count - tagLength)),
            tag: file.subdata(in: (file.count - tagLength)..<file.count)
        )
    }

    /// Serializes the header and returns bytes [0, 10+H).
    static func headerBytes(for header: VaultHeader) -> Data {
        let json = try! jsonEncoder.encode(header)  // cannot fail for these types
        return headerBytes(headerJSON: json)
    }

    /// Builds bytes [0, 10+H) from exact header JSON bytes (used by test vectors).
    static func headerBytes(headerJSON json: Data) -> Data {
        var out = magic
        out.append(UInt8(formatVersion >> 8))
        out.append(UInt8(formatVersion & 0xFF))
        let n = UInt32(json.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        out.append(json)
        return out
    }

    static let jsonEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    // MARK: Keys

    /// NFC-normalizes the password, encodes as UTF-8 and runs Argon2id.
    static func deriveKEK(password: String, parameters: KDFParameters) throws(VaultError) -> SymmetricKey {
        var passwordBytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { passwordBytes.wipe() }
        var raw = try Argon2.deriveKey(password: passwordBytes, parameters: parameters)
        defer { raw.wipe() }
        return SymmetricKey(data: raw)
    }

    static func keyWrapAAD(vaultId: UUID) -> Data {
        Data("hesperides:keywrap:v1:\(vaultId.uuidString)".utf8)
    }

    static func wrap(vaultKey: SymmetricKey, kek: SymmetricKey, vaultId: UUID, nonce: Data) -> KeyWrap {
        let box = try! AES.GCM.seal(
            vaultKey.withUnsafeBytes { Data($0) },
            using: kek,
            nonce: try! AES.GCM.Nonce(data: nonce),
            authenticating: keyWrapAAD(vaultId: vaultId)
        )
        return KeyWrap(alg: keyWrapAlgorithm, nonce: nonce, ciphertext: box.ciphertext + box.tag)
    }

    static func unwrap(_ wrap: KeyWrap, kek: SymmetricKey, vaultId: UUID) throws(VaultError) -> SymmetricKey {
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: wrap.nonce),
                ciphertext: wrap.ciphertext.prefix(32),
                tag: wrap.ciphertext.suffix(tagLength)
            )
            var raw = try AES.GCM.open(box, using: kek, authenticating: keyWrapAAD(vaultId: vaultId))
            defer { raw.wipe() }
            guard raw.count == 32 else { throw VaultError.wrongPasswordOrCorrupted }
            return SymmetricKey(data: raw)
        } catch {
            throw .wrongPasswordOrCorrupted
        }
    }

    // MARK: Payload

    static func pad(_ json: Data) -> Data {
        var plain = Data()
        let n = UInt32(json.count)
        plain.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        plain.append(json)
        let remainder = plain.count % paddingBlock
        if remainder != 0 { plain.append(Data(count: paddingBlock - remainder)) }
        return plain
    }

    static func unpad(_ plain: Data) throws(VaultError) -> Data {
        let plain = Data(plain)
        guard plain.count >= 4, plain.count % paddingBlock == 0 else { throw .payloadCorrupted }
        let n = Int(plain[0]) << 24 | Int(plain[1]) << 16 | Int(plain[2]) << 8 | Int(plain[3])
        guard n <= plain.count - 4 else { throw .payloadCorrupted }
        guard plain[(4 + n)...].allSatisfy({ $0 == 0 }) else { throw .payloadCorrupted }
        return plain.subdata(in: 4..<(4 + n))
    }

    /// Returns the complete file: headerBytes || nonce || ciphertext || tag.
    static func seal(payloadJSON: Data, vaultKey: SymmetricKey, headerBytes: Data, nonce: Data) -> Data {
        var plain = pad(payloadJSON)
        defer { plain.wipe() }
        let box = try! AES.GCM.seal(plain, using: vaultKey, nonce: try! AES.GCM.Nonce(data: nonce), authenticating: headerBytes)
        return headerBytes + nonce + box.ciphertext + box.tag
    }

    static func open(_ parsed: Parsed, vaultKey: SymmetricKey) throws(VaultError) -> Data {
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: parsed.nonce), ciphertext: parsed.ciphertext, tag: parsed.tag)
            plain = try AES.GCM.open(box, using: vaultKey, authenticating: parsed.headerBytes)
        } catch {
            throw .payloadCorrupted
        }
        var copy = plain
        defer { copy.wipe() }
        return try unpad(copy)
    }
}
