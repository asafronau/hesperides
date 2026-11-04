import CArgon2
import CryptoKit
import Foundation
import Testing
@testable import VaultCore

@Suite struct Argon2Tests {
    /// RFC 9106 §5.3 / upstream kats/argon2id (version 0x13).
    @Test func rfc9106Argon2idVector() {
        var password = [UInt8](repeating: 0x01, count: 32)
        var salt = [UInt8](repeating: 0x02, count: 16)
        var secret = [UInt8](repeating: 0x03, count: 8)
        var ad = [UInt8](repeating: 0x04, count: 12)
        var out = [UInt8](repeating: 0, count: 32)

        let status = out.withUnsafeMutableBufferPointer { outBuf in
            password.withUnsafeMutableBufferPointer { pwd in
                salt.withUnsafeMutableBufferPointer { s in
                    secret.withUnsafeMutableBufferPointer { sec in
                        ad.withUnsafeMutableBufferPointer { a in
                            var ctx = argon2_context(
                                out: outBuf.baseAddress, outlen: 32,
                                pwd: pwd.baseAddress, pwdlen: 32,
                                salt: s.baseAddress, saltlen: 16,
                                secret: sec.baseAddress, secretlen: 8,
                                ad: a.baseAddress, adlen: 12,
                                t_cost: 3, m_cost: 32, lanes: 4, threads: 4,
                                version: UInt32(ARGON2_VERSION_13.rawValue),
                                allocate_cbk: nil, free_cbk: nil, flags: 0
                            )
                            return argon2_ctx(&ctx, Argon2_id)
                        }
                    }
                }
            }
        }
        #expect(status == ARGON2_OK.rawValue)
        #expect(Data(out).hexString == "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659")
    }

    @Test func passwordIsNFCNormalized() throws {
        let composed = "caf\u{00E9}"     // é as one scalar
        let decomposed = "cafe\u{0301}"  // e + combining acute
        #expect(Array(composed.utf8) != Array(decomposed.utf8))
        let a = try VaultFile.deriveKEK(password: composed, parameters: fastKDF())
        let b = try VaultFile.deriveKEK(password: decomposed, parameters: fastKDF())
        #expect(a == b)
    }

    /// Prints how long the default (production) parameters take on this machine.
    /// Opt-in: HESPERIDES_BENCHMARK=1 swift test --filter defaultParametersTiming
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HESPERIDES_BENCHMARK"] == "1"))
    func defaultParametersTiming() throws {
        let start = ContinuousClock.now
        _ = try Argon2.deriveKey(password: Data("benchmark".utf8), parameters: .makeDefault())
        let elapsed = ContinuousClock.now - start
        print("Argon2id default parameters (256 MiB, t=5, p=4): \(elapsed)")
        #expect(elapsed < .seconds(5))
    }
}

@Suite struct VaultFileTests {
    @Test func createSealOpenRoundTrip() throws {
        var vault = try makeVault()
        vault.payload.upsert(sampleLogin())
        let file = try vault.sealed()

        #expect(file.prefix(4) == VaultFile.magic)

        let reopened = try UnlockedVault.open(file: file, password: "test password")
        #expect(reopened.payload == vault.payload)
        #expect(reopened.vaultID == vault.vaultID)
        #expect(!reopened.isReadOnly)
    }

    @Test func nothingSensitiveInPlaintext() throws {
        var vault = try makeVault()
        vault.payload.upsert(sampleLogin(title: "SuperSecretBank"))
        let file = try vault.sealed()
        let text = String(decoding: file, as: UTF8.self)
        for needle in ["SuperSecretBank", "user@example.com", "fake-P4ss!", "example.com", "login"] {
            #expect(!text.contains(needle), "\(needle) leaked into the file")
        }
    }

    @Test func payloadIsPaddedToKilobytes() throws {
        let vault = try makeVault()
        let parsed = try VaultFile.parse(try vault.sealed())
        #expect(parsed.ciphertext.count % VaultFile.paddingBlock == 0)
    }

    @Test func freshNonceEverySave() throws {
        let vault = try makeVault()
        let a = try VaultFile.parse(try vault.sealed())
        let b = try VaultFile.parse(try vault.sealed())
        #expect(a.nonce != b.nonce)
        #expect(a.ciphertext != b.ciphertext)
    }

    @Test func wrongPasswordFails() throws {
        let file = try makeVault().sealed()
        #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try UnlockedVault.open(file: file, password: "wrong")
        }
    }

    @Test func tamperedHeaderIsRejected() throws {
        let file = try makeVault().sealed()
        let parsed = try VaultFile.parse(file)
        // Flip a character inside the vault ID: still valid JSON + UUID, but authentication must fail.
        var tampered = file
        let json = String(decoding: parsed.headerBytes.dropFirst(VaultFile.prefixLength), as: UTF8.self)
        let idRange = json.range(of: parsed.header.vaultID.uuidString)!
        let offset = VaultFile.prefixLength + json.utf8.distance(from: json.startIndex, to: idRange.lowerBound)
        tampered[offset] = tampered[offset] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try UnlockedVault.open(file: tampered, password: "test password")
        }
    }

    @Test func tamperedCiphertextIsRejected() throws {
        var file = try makeVault().sealed()
        file[file.count - 100] ^= 0x01
        #expect(throws: VaultError.payloadCorrupted) {
            try UnlockedVault.open(file: file, password: "test password")
        }
    }

    @Test func truncatedAndForeignFilesAreRejected() {
        #expect(throws: VaultError.notAVault) { try UnlockedVault.open(file: Data("hello".utf8), password: "x") }
        #expect(throws: VaultError.notAVault) { try UnlockedVault.open(file: Data("HSPD".utf8), password: "x") }
    }

    @Test func unsupportedVersionIsRejected() throws {
        var file = try makeVault().sealed()
        file[5] = 2
        #expect(throws: VaultError.unsupportedFormatVersion(2)) { try UnlockedVault.open(file: file, password: "x") }
    }

    @Test func weakKDFParametersAreRejectedOnOpen() throws {
        // Built below the public API, which refuses to create such a vault in the first place.
        let weak = KDFParameters(memoryKiB: 8, iterations: 1, parallelism: 1, salt: Data(repeating: 1, count: 16))
        let vaultID = UUID()
        let key = SymmetricKey(size: .bits256)
        let kek = try VaultFile.deriveKEK(password: "x", parameters: weak)
        let header = VaultHeader(vaultID: vaultID, kdf: weak,
                                 keyWrap: VaultFile.wrap(vaultKey: key, kek: kek, vaultID: vaultID, nonce: Data(repeating: 1, count: 12)))
        let file = VaultFile.seal(payloadJSON: VaultPayload(vaultID: vaultID).encoded(), vaultKey: key,
                                  headerBytes: VaultFile.headerBytes(for: header), nonce: Data(repeating: 2, count: 12))
        #expect(throws: VaultError.kdfParametersTooWeak) { try UnlockedVault.open(file: file, password: "x") }
    }

    @Test func creatingWithInvalidKDFParametersFails() {
        let weak = KDFParameters(memoryKiB: 8, iterations: 1, parallelism: 1, salt: Data(repeating: 1, count: 16))
        #expect(throws: VaultError.kdfParametersTooWeak) { try UnlockedVault.create(password: "x", kdf: weak) }
    }

    @Test func unsupportedKDFAlgorithmIsRejected() throws {
        let json = #"{"alg":"scrypt","version":19,"memoryKiB":65536,"iterations":2,"parallelism":1,"salt":"AAAAAAAAAAAAAAAAAAAAAA=="}"#
        let kdf = try JSONDecoder().decode(KDFParameters.self, from: Data(json.utf8))
        #expect(throws: VaultError.unsupportedKDF) { try kdf.validate() }
    }

    @Test func verifyPassword() throws {
        let vault = try makeVault(password: "right")
        #expect(vault.verify(password: "right"))
        #expect(!vault.verify(password: "wrong"))
    }

    @Test func nonZeroPaddingIsRejected() throws {
        let vault = try makeVault()
        let file = try vault.sealed()
        let parsed = try VaultFile.parse(file)
        // Re-seal a plaintext whose padding contains a non-zero byte, using the real key.
        let key = try VaultFile.unwrap(parsed.header.keyWrap, kek: VaultFile.deriveKEK(password: "test password", parameters: parsed.header.kdf), vaultID: parsed.header.vaultID)
        var plain = VaultFile.pad(vault.payload.encoded())
        plain[plain.count - 1] = 0xFF
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: parsed.nonce), authenticating: parsed.headerBytes)
        let bad = parsed.headerBytes + parsed.nonce + box.ciphertext + box.tag
        #expect(throws: VaultError.payloadCorrupted) { try UnlockedVault.open(file: bad, password: "test password") }
    }
}

@Suite struct MasterPasswordTests {
    @Test func changePasswordKeepsContentsAndReplacesPassword() throws {
        var vault = try makeVault(password: "old")
        vault.payload.upsert(sampleLogin())
        let oldSalt = vault.header.kdf.salt
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF(salt: Data(repeating: 7, count: 16)))
        #expect(vault.header.kdf.salt != oldSalt)

        let file = try vault.sealed()
        #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: file, password: "old") }
        let reopened = try UnlockedVault.open(file: file, password: "new")
        #expect(reopened.payload == vault.payload)
        #expect(reopened.vaultID == vault.vaultID)
    }

    @Test func changePasswordRequiresCurrent() throws {
        var vault = try makeVault(password: "old")
        #expect(throws: VaultError.wrongPasswordOrCorrupted) {
            try vault.changePassword(current: "nope", new: "new", kdf: fastKDF())
        }
    }

    @Test func changePasswordRotatesTheVaultKey() throws {
        var vault = try makeVault(password: "old")
        let oldSyncKey = vault.syncKey
        let oldFile = try vault.sealed()
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())
        #expect(vault.syncKey != oldSyncKey)
        // Someone who unwrapped the old key from an old copy cannot read new saves.
        let old = try UnlockedVault.open(file: oldFile, password: "old")
        #expect(throws: VaultError.payloadCorrupted) { try old.openSibling(file: try vault.sealed()) }
    }

    @Test func reencryptMovesOldFilesToTheNewPassword() throws {
        var vault = try makeVault(password: "old")
        vault.payload.upsert(sampleLogin(title: "Backed up"))
        let oldFile = try vault.sealed()
        let previous = vault
        try vault.changePassword(current: "old", new: "new", kdf: fastKDF())

        #expect(throws: VaultError.payloadCorrupted) { try vault.reencrypt(file: oldFile) }  // needs the old key
        let reencrypted = try vault.reencrypt(file: oldFile, previous: previous)
        #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: reencrypted, password: "old") }
        let opened = try UnlockedVault.open(file: reencrypted, password: "new")
        #expect(opened.payload.records.first?.title == "Backed up")
    }

    @Test func reencryptRejectsOtherVaults() throws {
        let a = try makeVault()
        let b = try makeVault()
        #expect(throws: VaultError.vaultIDMismatch) { try a.reencrypt(file: try b.sealed()) }
    }

    @Test func kdfUpperBoundsAreEnforced() throws {
        let slow = KDFParameters(memoryKiB: KDFParameters.minimumMemoryKiB, iterations: KDFParameters.maximumIterations + 1,
                                 parallelism: 1, salt: Data(repeating: 1, count: 16))
        #expect(throws: VaultError.kdfParametersTooLarge) { try slow.validate() }
    }
}
