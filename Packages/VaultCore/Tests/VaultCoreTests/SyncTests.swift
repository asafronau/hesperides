import CryptoKit
import Foundation
import Network
import Testing
@testable import VaultCore

@Suite struct SyncCryptoTests {
    @Test func syncKeysMatchAcrossDevicesAndDifferAcrossVaults() throws {
        let a = try makeVault(password: "pw")
        let b = try UnlockedVault.open(file: try a.sealed(), password: "pw")
        let other = try makeVault(password: "pw")
        #expect(a.syncKey == b.syncKey)
        #expect(a.syncKey != other.syncKey)
    }

    @Test func advertisementsAreRecognisableOnlyWithTheKeyAndChangeEveryTime() throws {
        let vault = try makeVault()
        let other = try makeVault()
        let first = SyncAdvertisement.sync(syncKey: vault.syncKey, instance: "abcd1234ef56", kind: "Mac")
        let second = SyncAdvertisement.sync(syncKey: vault.syncKey, instance: "abcd1234ef56", kind: "Mac")
        #expect(first.belongs(toVaultWith: vault.syncKey))
        #expect(!first.belongs(toVaultWith: other.syncKey))
        #expect(first.nonce != second.nonce && first.tag != second.tag)  // not trackable across sessions

        let parsed = try #require(SyncAdvertisement(txt: first.txtRecord))
        #expect(parsed == first)
        #expect(SyncAdvertisement(txt: ["mode": "bogus", "id": "x"]) == nil)
        #expect(first.serviceName == "Hesperides Mac ABCD")
        #expect(!SyncAdvertisement.pairing(instance: "abcd1234ef56", kind: "Mac").belongs(toVaultWith: vault.syncKey))
    }

    @Test func advertisementsFromTheNetworkAreValidated() throws {
        let valid = SyncAdvertisement.pairing(instance: SyncAdvertisement.makeInstanceID(), kind: "iPhone").txtRecord
        #expect(SyncAdvertisement(txt: valid) != nil)
        // Wrong-length, non-hex or uppercase IDs are refused.
        for id in ["", "abc", "abcd1234ef567", "ABCD1234EF56", "abcd1234ef5g", "abcd 1234ef5"] {
            #expect(SyncAdvertisement(txt: valid.merging(["id": id]) { $1 }) == nil, "id \(id)")
        }
        // Anything but a known device kind is shown generically, so names can't be spoofed.
        #expect(SyncAdvertisement(txt: valid.merging(["kind": "Jane's iPhone \u{202E}"]) { $1 })?.kind == "Device")
        // Sync adverts need a well-formed nonce and tag.
        let vault = try makeVault()
        let sync = SyncAdvertisement.sync(syncKey: vault.syncKey, instance: "abcd1234ef56", kind: "Mac").txtRecord
        #expect(SyncAdvertisement(txt: sync) != nil)
        #expect(SyncAdvertisement(txt: sync.filter { $0.key != "tag" }) == nil)
        #expect(SyncAdvertisement(txt: sync.merging(["nonce": "zz"]) { $1 }) == nil)
    }

    @Test func textFromAnotherDeviceIsSanitized() {
        #expect(SyncProtocol.sanitized("Jane\u{202E}s iPhone\n") == "Janes iPhone")
        #expect(SyncProtocol.sanitized(String(repeating: "x", count: 500))?.count == 80)
        #expect(SyncProtocol.sanitized("\u{0007}\u{200B}") == nil)
        #expect(SyncProtocol.sanitized(nil) == nil)
    }

    @Test func pairingCodesAreValidAndForgivingToType() throws {
        for _ in 0..<200 {
            let code = SyncCrypto.makePairingCode()
            #expect(code.count == SyncCrypto.pairingCodeLength + 2)  // two dashes
            #expect(SyncCrypto.normalizePairingCode(code) == code.replacingOccurrences(of: "-", with: ""))
        }
        // Typing is forgiving: case, separators, and look-alike letters.
        #expect(SyncCrypto.normalizePairingCode("abcd efgh jkm0") == "ABCDEFGHJKM0")
        #expect(SyncCrypto.normalizePairingCode("ABCD-EFGH-JKMO") == "ABCDEFGHJKM0")
        #expect(SyncCrypto.normalizePairingCode("ABCD-EFGH-JKM") == nil)   // too short
        #expect(SyncCrypto.normalizePairingCode("ABCD-EFGH-JKMU") == nil)  // U is not in the alphabet
        let key = try #require(SyncCrypto.pairingKey(code: "ABCD-EFGH-JKMN"))
        #expect(SyncCrypto.pairingKey(code: "abcdefghjkmn") == key)
        #expect(SyncCrypto.pairingKey(code: "ABCD-EFGH-JKMP") != key)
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

    /// Asserts that `operation` fails with a rejected handshake, not a timeout.
    func expectHandshakeFailure(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("expected the connection to fail")
        } catch let error as SyncError {
            guard case .handshakeFailed = error else { Issue.record("expected handshakeFailed, got \(error)"); return }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func fullSyncOverTLS() async throws {
        var a = try makeVault(password: "pw")
        let b = Box(try UnlockedVault.open(file: try a.sealed(), password: "pw"))
        // Old timestamps, to show that sync carries them over rather than stamping new ones.
        let created = Date(unixMilliseconds: 1_700_000_000_000)
        let edited = Date(unixMilliseconds: 1_710_000_000_000)
        var onA = sampleLogin(title: "Only on A")
        onA.createdAt = created
        a.payload.upsert(onA, now: created)
        onA.fields["password"] = "fake-changed"
        a.payload.upsert(onA, now: edited)
        b.with { $0.payload.upsert(sampleLogin(title: "Only on B")) }
        let original = try #require(a.payload.record(onA.id))

        let responderError = Box<Error?>(nil)
        let listener = try SyncListener(psk: b.value.syncKey, advertisement: nil, loopbackOnly: true) { connection in
            Task {
                do {
                    try await connection.open()
                    try await SyncProtocol.respondToSync(on: connection, device: "B") { file, _ in
                        try b.with { vault in
                            _ = try vault.merge(sibling: vault.openSibling(file: file))
                            return try vault.sealed()
                        }
                    }
                } catch { responderError.with { $0 = error } }
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let connection = SyncConnection(endpoint: endpoint(port), psk: a.syncKey)
        try await connection.open()
        let tls = try #require(connection.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata)
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue
        #expect(suite == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))

        let reply = try await SyncProtocol.initiateSync(on: connection, file: a.sealed(), device: "A")
        connection.close()
        #expect(reply.device == "B")
        _ = try a.merge(sibling: a.openSibling(file: reply.file))

        #expect(responderError.value == nil)
        #expect(Set(a.payload.activeRecords.map(\.title)) == ["Only on A", "Only on B"])
        #expect(Set(a.payload.records) == Set(b.value.payload.records))
        let synced = try #require(b.value.payload.record(onA.id))
        #expect(synced == original)
        #expect(synced.createdAt == created)
        #expect(synced.modifiedAt == edited)
        #expect(synced.passwordChangedAt == edited)
    }

    @Test func differentVaultCannotConnect() async throws {
        let mine = try makeVault()
        let stranger = try makeVault()
        let listener = try SyncListener(psk: mine.syncKey, advertisement: nil, loopbackOnly: true) { connection in
            Task { try? await connection.open() }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let connection = SyncConnection(endpoint: endpoint(port), psk: stranger.syncKey)
        defer { connection.close() }
        await expectHandshakeFailure { try await connection.open(timeout: .seconds(5)) }
    }

    @Test func pairingTransfersVaultWithRightCodeOnly() async throws {
        let existing = try makeVault(password: "pw")
        let file = try existing.sealed()
        let code = SyncCrypto.makePairingCode()
        let listener = try SyncListener(psk: try #require(SyncCrypto.pairingKey(code: code)), advertisement: nil, loopbackOnly: true) { connection in
            Task {
                try? await connection.open()
                _ = try? await SyncProtocol.answerPairing(on: connection, device: "Mac", file: file)
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let wrongCode = SyncCrypto.makePairingCode()
        let bad = SyncConnection(endpoint: endpoint(port), psk: try #require(SyncCrypto.pairingKey(code: wrongCode)))
        await expectHandshakeFailure { try await bad.open(timeout: .seconds(5)) }
        bad.close()

        let good = SyncConnection(endpoint: endpoint(port), psk: try #require(SyncCrypto.pairingKey(code: code)))
        try await good.open()
        let received = try await SyncProtocol.requestPairing(on: good, device: "iPhone")
        good.close()
        let opened = try UnlockedVault.open(file: received, password: "pw")
        #expect(opened.vaultID == existing.vaultID)
    }

    /// Opens a loopback listener whose handler runs `respond` on each connection.
    func loopback(psk: SymmetricKey, _ respond: @escaping @Sendable (SyncConnection) async throws -> Void) async throws -> (SyncListener, UInt16) {
        let listener = try SyncListener(psk: psk, advertisement: nil, loopbackOnly: true) { connection in
            Task {
                try? await connection.open()
                try? await respond(connection)
            }
        }
        return (listener, try await listener.start())
    }

    @Test func responderErrorReachesInitiator() async throws {
        let vault = try makeVault()
        let (listener, port) = try await loopback(psk: vault.syncKey) { connection in
            try await SyncProtocol.respondToSync(on: connection, device: "B") { _, _ in throw VaultError.readOnly }
        }
        defer { listener.stop() }
        let connection = SyncConnection(endpoint: endpoint(port), psk: vault.syncKey)
        defer { connection.close() }
        try await connection.open()
        await #expect(throws: SyncError.remote(VaultError.readOnly.localizedDescription)) {
            _ = try await SyncProtocol.initiateSync(on: connection, file: vault.sealed(), device: "A")
        }
    }

    @Test func pairingRejectsAReplyThatIsNotAVault() async throws {
        let key = try #require(SyncCrypto.pairingKey(code: SyncCrypto.makePairingCode()))
        let (listener, port) = try await loopback(psk: key) { connection in
            _ = try await SyncProtocol.answerPairing(on: connection, device: "Mac", file: Data("not a vault".utf8))
        }
        defer { listener.stop() }
        let connection = SyncConnection(endpoint: endpoint(port), psk: key)
        defer { connection.close() }
        try await connection.open()
        await #expect(throws: VaultError.notAVault) { _ = try await SyncProtocol.requestPairing(on: connection, device: "iPhone") }
    }

    /// A peer that accepts TCP but never speaks must not hang us.
    @Test func silentPeerTimesOut() async throws {
        let silent = try NWListener(using: .tcp, on: .any)
        let held = Box<[NWConnection]>([])
        silent.newConnectionHandler = { connection in
            held.with { $0.append(connection) }
            connection.start(queue: .global())  // accept, then say nothing
        }
        let ready = Box(false)
        silent.stateUpdateHandler = { if case .ready = $0 { ready.with { $0 = true } } }
        silent.start(queue: .global())
        defer { silent.cancel(); held.value.forEach { $0.cancel() } }
        while !ready.value { try await Task.sleep(for: .milliseconds(10)) }
        let port = try #require(silent.port?.rawValue)

        let vault = try makeVault()
        let connection = SyncConnection(endpoint: endpoint(port), psk: vault.syncKey)
        let start = ContinuousClock.now
        await #expect(throws: SyncError.timedOut) { try await connection.open(timeout: .seconds(1)) }
        #expect(ContinuousClock.now - start < .seconds(4))
    }
}
