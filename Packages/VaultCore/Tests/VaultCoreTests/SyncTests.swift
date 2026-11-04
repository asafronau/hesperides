import CryptoKit
import Foundation
import Network
import Testing
@testable import VaultCore

@Suite struct SyncMergeTests {
    /// Two devices holding the same vault (as after pairing).
    func twoDevices() throws -> (UnlockedVault, UnlockedVault) {
        let a = try makeVault(password: "pw")
        let b = try UnlockedVault.open(file: try a.sealed(), password: "pw")
        return (a, b)
    }

    @Test func devicesConverge() throws {
        var (a, b) = try twoDevices()
        a.payload.upsert(sampleLogin(title: "From A"))
        b.payload.upsert(sampleLogin(title: "From B"))

        // Initiator A sends; responder B merges and replies; A merges the reply.
        let outcomeB = try b.merge(sibling: b.openSibling(file: a.sealed()))
        let outcomeA = try a.merge(sibling: a.openSibling(file: b.sealed()))
        #expect(outcomeB.recordsChanged == 1)
        #expect(outcomeA.recordsChanged == 1)
        #expect(Set(a.payload.records) == Set(b.payload.records))
        #expect(a.payload.activeRecords.count == 2)
    }

    @Test func sameTimestampConflictConvergesDeterministically() throws {
        var (a, b) = try twoDevices()
        let base = sampleLogin(title: "Base")
        let t = Date(unixMilliseconds: 1_800_000_000_000)
        a.payload.upsert(base, now: t)
        b.payload.upsert(base, now: t)
        var ra = base; ra.title = "Edited on A"
        var rb = base; rb.title = "Edited on B"
        a.payload.upsert(ra, now: t.addingTimeInterval(5))
        b.payload.upsert(rb, now: t.addingTimeInterval(5))

        _ = try b.merge(sibling: b.openSibling(file: a.sealed()))
        _ = try a.merge(sibling: a.openSibling(file: b.sealed()))
        #expect(a.payload.record(base.id) == b.payload.record(base.id))
    }

    @Test func newerMasterPasswordIsAdopted() throws {
        var (a, b) = try twoDevices()
        try a.changePassword(current: "pw", new: "new pw", kdf: fastKDF(salt: Data(repeating: 3, count: 16)))

        let outcome = try b.merge(sibling: b.openSibling(file: a.sealed()))
        #expect(outcome.adoptedNewerPassword)
        #expect(b.header == a.header)

        // B's saved file now opens with the new password only.
        let file = try b.sealed()
        #expect(throws: VaultError.wrongPasswordOrCorrupted) { try UnlockedVault.open(file: file, password: "pw") }
        _ = try UnlockedVault.open(file: file, password: "new pw")

        // Merging back does not flip it again.
        let back = try a.merge(sibling: a.openSibling(file: b.sealed()))
        #expect(!back.adoptedNewerPassword)
    }

    @Test func siblingOfAnotherVaultIsRejected() throws {
        let a = try makeVault()
        let other = try makeVault()
        #expect(throws: VaultError.vaultIDMismatch) { try a.openSibling(file: other.sealed()) }
    }

    @Test func syncKeysMatchAcrossDevicesAndDifferAcrossVaults() throws {
        let (a, b) = try twoDevices()
        let other = try makeVault(password: "pw")
        #expect(a.syncKey == b.syncKey)
        #expect(a.syncKey != other.syncKey)
        #expect(SyncCrypto.advertisementTag(syncKey: a.syncKey) == SyncCrypto.advertisementTag(syncKey: b.syncKey))
        #expect(SyncCrypto.advertisementTag(syncKey: a.syncKey).count == 16)
    }

    @Test func pairingCodes() {
        for _ in 0..<200 {
            let code = SyncCrypto.makePairingCode()
            #expect(code.count == 6 && code.allSatisfy { $0.isNumber })
        }
        #expect(SyncCrypto.pairingKey(code: "123456") == SyncCrypto.pairingKey(code: "123456"))
        #expect(SyncCrypto.pairingKey(code: "123456") != SyncCrypto.pairingKey(code: "123457"))
    }
}

/// End-to-end over real TLS-PSK on 127.0.0.1.
@Suite(.serialized) struct SyncTransportTests {
    final class Box<T>: @unchecked Sendable {
        var value: T
        let lock = NSLock()
        init(_ value: T) { self.value = value }
        func with<R>(_ body: (inout T) throws -> R) rethrows -> R { lock.lock(); defer { lock.unlock() }; return try body(&value) }
    }

    func endpoint(_ port: UInt16) -> NWEndpoint { .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!) }

    @Test func fullSyncOverTLS() async throws {
        let a0 = try makeVault(password: "pw")
        var a = a0
        let b = Box(try UnlockedVault.open(file: try a0.sealed(), password: "pw"))
        a.payload.upsert(sampleLogin(title: "Only on A"))
        b.with { $0.payload.upsert(sampleLogin(title: "Only on B")) }

        let done = Box<Error?>(nil)
        let listener = try SyncListener(psk: b.value.syncKey, serviceName: nil, loopbackOnly: true) { connection in
            Task {
                do {
                    try await connection.open()
                    try await SyncProtocol.respondToSync(on: connection, device: "B") { file, _ in
                        try b.with { vault in
                            _ = try vault.merge(sibling: vault.openSibling(file: file))
                            return try vault.sealed()
                        }
                    }
                } catch { done.with { $0 = error } }
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let connection = SyncConnection(endpoint: endpoint(port), psk: a.syncKey)
        try await connection.open()
        if let tls = connection.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            let meta = tls.securityProtocolMetadata
            let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta).rawValue
            let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(meta).rawValue
            print(String(format: "Negotiated TLS version 0x%04x, suite 0x%04x", version, suite))
            #expect(suite == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
        }
        let reply = try await SyncProtocol.initiateSync(on: connection, file: a.sealed(), device: "A")
        connection.close()
        #expect(reply.device == "B")
        _ = try a.merge(sibling: a.openSibling(file: reply.file))

        #expect(done.value == nil)
        #expect(Set(a.payload.activeRecords.map(\.title)) == ["Only on A", "Only on B"])
        #expect(Set(a.payload.records) == Set(b.value.payload.records))
    }

    @Test func differentVaultCannotConnect() async throws {
        let mine = try makeVault()
        let stranger = try makeVault()
        let listener = try SyncListener(psk: mine.syncKey, serviceName: nil, loopbackOnly: true) { connection in
            Task { try? await connection.open() }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let connection = SyncConnection(endpoint: endpoint(port), psk: stranger.syncKey)
        await #expect(throws: (any Error).self) {
            try await connection.open(timeout: .seconds(5))
            // If the handshake were (wrongly) accepted, exchanging data must still fail.
            _ = try await SyncProtocol.initiateSync(on: connection, file: stranger.sealed(), device: "X")
        }
        connection.close()
    }

    @Test func pairingTransfersVaultWithRightCodeOnly() async throws {
        let existing = try makeVault(password: "pw")
        let file = try existing.sealed()
        let code = SyncCrypto.makePairingCode()
        let listener = try SyncListener(psk: SyncCrypto.pairingKey(code: code), serviceName: nil, loopbackOnly: true) { connection in
            Task {
                try? await connection.open()
                _ = try? await SyncProtocol.answerPairing(on: connection, device: "Mac", file: file)
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        // Wrong code: no vault.
        let wrongCode = code == "000000" ? "000001" : "000000"
        let bad = SyncConnection(endpoint: endpoint(port), psk: SyncCrypto.pairingKey(code: wrongCode))
        await #expect(throws: (any Error).self) {
            try await bad.open(timeout: .seconds(5))
            _ = try await SyncProtocol.requestPairing(on: bad, device: "iPhone")
        }
        bad.close()

        // Right code: the vault arrives and opens with the master password.
        let good = SyncConnection(endpoint: endpoint(port), psk: SyncCrypto.pairingKey(code: code))
        try await good.open()
        let received = try await SyncProtocol.requestPairing(on: good, device: "iPhone")
        good.close()
        let opened = try UnlockedVault.open(file: received, password: "pw")
        #expect(opened.vaultID == existing.vaultID)
    }
}
