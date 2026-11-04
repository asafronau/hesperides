import CryptoKit
import Foundation
import Testing
@testable import VaultCore

/// Format test vectors (VAULT_FORMAT.md §8). Other implementations (e.g. Android) must
/// reproduce `expectedKEK` and `expectedFile` exactly from the inputs.
///
/// Regenerate after an intentional format change with:
///   HESPERIDES_WRITE_VECTORS=1 swift test --filter VectorTests
struct FormatVector: Codable {
    var description: String
    /// Exactly as typed; implementations must NFC-normalize before Argon2id.
    var password: String
    var kdf: KDF
    var vaultKey: String
    var wrapNonce: String
    var payloadNonce: String
    /// Exact header JSON bytes (UTF-8). They are part of the AAD, so they must not be re-serialized.
    var headerJSON: String
    /// Exact payload JSON bytes (UTF-8) before padding.
    var payloadJSON: String
    var expectedKEK: String
    var expectedFile: String

    struct KDF: Codable {
        var memoryKiB: UInt32
        var iterations: UInt32
        var parallelism: UInt32
        var salt: String
    }
}

@Suite struct VectorTests {
    static let fixtureURL = Bundle.module.url(forResource: "Fixtures/vectors/v1-vectors", withExtension: "json")

    static func inputs() -> [FormatVector] {
        let vaultID = UUID(uuidString: "8C1D3E3A-4B6F-4A52-9C7E-2F0B9D51A6C4")!
        func vector(_ description: String, password: String, parallelism: UInt32, seed: UInt8, payload: String) -> FormatVector {
            FormatVector(
                description: description,
                password: password,
                kdf: .init(memoryKiB: 65536, iterations: 2, parallelism: parallelism, salt: Data(repeating: seed, count: 16).hexString),
                vaultKey: Data((0..<32).map { UInt8($0) &+ seed }).hexString,
                wrapNonce: Data(repeating: seed &+ 1, count: 12).hexString,
                payloadNonce: Data(repeating: seed &+ 2, count: 12).hexString,
                headerJSON: "", payloadJSON: payload, expectedKEK: "", expectedFile: ""
            )
        }
        let empty = #"{"createdAt":1793750400000,"records":[],"schemaVersion":1,"settings":{"autoLockSeconds":300,"clipboardClearSeconds":30,"generator":{"digits":true,"length":16,"letters":true,"special":true,"specialAllowlist":"!@#$%^&*()-_=+[]{};:,.<>?/~"}},"templates":[],"vaultId":"\#(vaultID.uuidString)"}"#
        let oneLogin = #"{"createdAt":1793750400000,"records":[{"createdAt":1793750400000,"customFields":[],"deletedAt":null,"favorite":false,"fields":{"notes":"","password":"fake-P4ss!","username":"user@example.com","website":"https://example.com"},"id":"0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B","modifiedAt":1793750400000,"templateId":"login","templateVersion":1,"title":"Example","trashedAt":null}],"schemaVersion":1,"settings":{"autoLockSeconds":300,"clipboardClearSeconds":30,"generator":{"digits":true,"length":16,"letters":true,"special":true,"specialAllowlist":"!@#$%^&*()-_=+[]{};:,.<>?/~"}},"templates":[],"vaultId":"\#(vaultID.uuidString)"}"#
        return [
            vector("Empty vault, ASCII password", password: "correct horse battery staple", parallelism: 1, seed: 0x10, payload: empty),
            vector("One login; NFD password (must be NFC-normalized); 2 lanes", password: "cafe\u{0301} \u{2713} pa55", parallelism: 2, seed: 0x20, payload: oneLogin),
        ].map { complete($0, vaultID: vaultID) }
    }

    /// Fills in header and expected outputs using this implementation.
    static func complete(_ v: FormatVector, vaultID: UUID) -> FormatVector {
        var v = v
        let kdf = KDFParameters(memoryKiB: v.kdf.memoryKiB, iterations: v.kdf.iterations, parallelism: v.kdf.parallelism, salt: Data(hex: v.kdf.salt))
        let kek = try! VaultFile.deriveKEK(password: v.password, parameters: kdf)
        let wrap = VaultFile.wrap(vaultKey: SymmetricKey(data: Data(hex: v.vaultKey)), kek: kek, vaultID: vaultID, nonce: Data(hex: v.wrapNonce))
        let header = VaultHeader(vaultID: vaultID, kdf: kdf, keyWrap: wrap)
        v.headerJSON = String(decoding: try! VaultFile.jsonEncoder.encode(header), as: UTF8.self)
        v.expectedKEK = kek.withUnsafeBytes { Data($0) }.hexString
        v.expectedFile = VaultFile.seal(
            payloadJSON: Data(v.payloadJSON.utf8),
            vaultKey: SymmetricKey(data: Data(hex: v.vaultKey)),
            headerBytes: VaultFile.headerBytes(headerJSON: Data(v.headerJSON.utf8)),
            nonce: Data(hex: v.payloadNonce)
        ).hexString
        return v
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HESPERIDES_WRITE_VECTORS"] == "1"))
    func writeVectors() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/vectors/v1-vectors.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Self.inputs()).write(to: url)
        print("Wrote \(url.path)")
    }

    @Test func vectorsMatch() throws {
        let url = try #require(Self.fixtureURL, "Missing fixture; run with HESPERIDES_WRITE_VECTORS=1")
        let vectors = try JSONDecoder().decode([FormatVector].self, from: Data(contentsOf: url))
        #expect(vectors.count == 2)
        for v in vectors {
            let file = Data(hex: v.expectedFile)

            // Independent decode path: parse → derive → unwrap → open.
            let parsed = try VaultFile.parse(file)
            #expect(parsed.headerBytes == VaultFile.headerBytes(headerJSON: Data(v.headerJSON.utf8)))
            let kek = try VaultFile.deriveKEK(password: v.password, parameters: parsed.header.kdf)
            #expect(kek.withUnsafeBytes { Data($0) }.hexString == v.expectedKEK, "\(v.description): KEK")
            let opened = try UnlockedVault.open(file: file, password: v.password)
            #expect(String(decoding: opened.payload.encoded(), as: UTF8.self) == v.payloadJSON, "\(v.description): payload")

            // Encode path must reproduce the exact bytes.
            let vaultID = parsed.header.vaultID
            #expect(Self.complete(v, vaultID: vaultID).expectedFile == v.expectedFile, "\(v.description): file bytes")
        }
    }
}
