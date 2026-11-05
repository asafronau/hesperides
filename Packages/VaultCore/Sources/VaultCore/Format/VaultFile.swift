import CryptoKit
import Foundation

public struct KeyWrap: Codable, Equatable, Sendable {
    public let alg: String
    public let nonce: Data
    public let ciphertext: Data
}

/// Plaintext (but authenticated) header. See VAULT_FORMAT.md §2.
public struct VaultHeader: Codable, Equatable, Sendable {
    public let vaultID: UUID
    public let kdf: KDFParameters
    public let keyWrap: KeyWrap

    enum CodingKeys: String, CodingKey {
        case vaultID = "vaultId"
        case kdf, keyWrap
    }

    /// Reads only the header of a vault file (no password needed).
    public init(file: Data) throws(VaultError) {
        self = try VaultFile.parse(file).header
    }

    init(vaultID: UUID, kdf: KDFParameters, keyWrap: KeyWrap) {
        self.vaultID = vaultID
        self.kdf = kdf
        self.keyWrap = keyWrap
    }
}

/// Low-level codec for the v1 binary layout (VAULT_FORMAT.md §1, §3, §4).
/// Every function is deterministic given its inputs; randomness is supplied by callers.
enum VaultFile {
    static let magic = Data("HSPD".utf8)
    static let formatVersion: UInt16 = 1
    /// magic (4) + version (2) + header length (4)
    static let prefixLength = 10
    static let keyLength = 32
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
        guard file.count >= prefixLength, file.count <= VaultRepository.maximumFileSize, file.prefix(4) == magic else { throw .notAVault }
        let version = file.uint16BE(at: 4)
        guard version == formatVersion else { throw .unsupportedFormatVersion(version) }
        let headerLength = Int(file.uint32BE(at: 6))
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
              header.keyWrap.ciphertext.count == keyLength + tagLength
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
        out.appendBigEndian(formatVersion)
        out.appendBigEndian(UInt32(json.count))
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
        var raw = try Argon2.deriveKey(password: passwordBytes, parameters: parameters, length: keyLength)
        defer { raw.wipe() }
        return SymmetricKey(data: raw)
    }

    static func keyWrapAAD(vaultID: UUID) -> Data {
        Data("hesperides:keywrap:v1:\(vaultID.uuidString)".utf8)
    }

    static func wrap(vaultKey: SymmetricKey, kek: SymmetricKey, vaultID: UUID, nonce: Data) -> KeyWrap {
        var raw = vaultKey.withUnsafeBytes { Data($0) }
        defer { raw.wipe() }
        let box = try! AES.GCM.seal(raw, using: kek, nonce: try! AES.GCM.Nonce(data: nonce), authenticating: keyWrapAAD(vaultID: vaultID))
        return KeyWrap(alg: keyWrapAlgorithm, nonce: nonce, ciphertext: box.ciphertext + box.tag)
    }

    static func unwrap(_ wrap: KeyWrap, kek: SymmetricKey, vaultID: UUID) throws(VaultError) -> SymmetricKey {
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: wrap.nonce),
                ciphertext: wrap.ciphertext.prefix(keyLength),
                tag: wrap.ciphertext.suffix(tagLength)
            )
            var raw = try AES.GCM.open(box, using: kek, authenticating: keyWrapAAD(vaultID: vaultID))
            defer { raw.wipe() }
            guard raw.count == keyLength else { throw VaultError.wrongPasswordOrCorrupted }
            return SymmetricKey(data: raw)
        } catch {
            throw .wrongPasswordOrCorrupted
        }
    }

    // MARK: Payload

    /// `uint32(L) || json || zero padding` to a multiple of `paddingBlock` (VAULT_FORMAT.md §4).
    static func pad(_ json: Data) -> Data {
        var plain = Data()
        plain.appendBigEndian(UInt32(json.count))
        plain.append(json)
        let remainder = plain.count % paddingBlock
        if remainder != 0 { plain.append(Data(count: paddingBlock - remainder)) }
        return plain
    }

    static func unpad(_ plain: Data) throws(VaultError) -> Data {
        let plain = Data(plain)
        guard plain.count >= 4, plain.count % paddingBlock == 0 else { throw .payloadCorrupted }
        let n = Int(plain.uint32BE(at: 0))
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
        var plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: parsed.nonce), ciphertext: parsed.ciphertext, tag: parsed.tag)
            plain = try AES.GCM.open(box, using: vaultKey, authenticating: parsed.headerBytes)
        } catch {
            throw .payloadCorrupted
        }
        defer { plain.wipe() }
        return try unpad(plain)
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    /// Reads a big-endian UInt16 at `offset` from the start (the data must be 0-indexed).
    func uint16BE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
    }

    /// Reads a big-endian UInt32 at `offset` from the start (the data must be 0-indexed).
    func uint32BE(at offset: Int) -> UInt32 {
        UInt32(self[offset]) << 24 | UInt32(self[offset + 1]) << 16 | UInt32(self[offset + 2]) << 8 | UInt32(self[offset + 3])
    }
}
