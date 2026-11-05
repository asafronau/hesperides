import CryptoKit
import Foundation
import Network
import Testing
@testable import VaultCore

/// Regression tests for defences against hostile files, stale writers, clock skew and
/// malformed input (security audit, DESIGN.md §3).
@Suite struct HardeningTests {
    /// A vault file whose header asks for `kdf` (the payload is junk: only parsing matters).
    func vaultFile(kdf: KDFParameters) throws -> Data {
        let real = try makeVault()
        let header = VaultHeader(vaultID: real.vaultID, kdf: kdf, keyWrap: real.header.keyWrap)
        return VaultFile.seal(payloadJSON: Data("{}".utf8), vaultKey: SymmetricKey(size: .bits256),
                              headerBytes: VaultFile.headerBytes(for: header), nonce: Data(repeating: 1, count: 12))
    }

    @Test func replacingRefusesFilesThatWouldBeTooExpensiveToOpen() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        let hostile = try vaultFile(kdf: KDFParameters(memoryKiB: KDFParameters.minimumMemoryKiB,
                                                       iterations: KDFParameters.maximumIterations + 1,
                                                       parallelism: 1, salt: Data(repeating: 7, count: 16)))
        #expect(throws: VaultError.kdfParametersTooLarge) { try repo.replaceVault(with: hostile) }
        #expect(!repo.vaultExists)
    }

    @Test func aStaleCopyCannotOverwriteTheVaultAfterAPasswordChange() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        let before = try makeVault(password: "old")
        try repo.write(before.sealed())
        var after = before
        try after.changePassword(current: "old", new: "new", kdf: fastKDF(salt: Data(repeating: 9, count: 16)))
        try repo.commitPasswordChange(from: before, to: after)

        #expect(throws: VaultError.changedOnDisk) { try repo.write(before.sealed()) }
        try repo.write(after.sealed())
        _ = try UnlockedVault.open(file: repo.readVault(), password: "new")
        // A second change from the stale copy is refused as well.
        var again = before
        try again.changePassword(current: "old", new: "other", kdf: fastKDF(salt: Data(repeating: 8, count: 16)))
        #expect(throws: VaultError.changedOnDisk) { try repo.commitPasswordChange(from: before, to: again) }
    }

    @Test func keptBackupsAreNeverPrunedAway() throws {
        let repo = VaultRepository(directory: tempDirectory())
        defer { try? FileManager.default.removeItem(at: repo.directory) }
        let original = try makeVault(password: "original")
        try repo.write(original.sealed())
        let other = try makeVault(password: "other")
        for _ in 0..<8 { try repo.replaceVault(with: other.sealed()) }

        let kept = repo.listBackups().filter(\.isKept)
        #expect(kept.count == 8)
        // The oldest kept backup is the original vault.
        _ = try UnlockedVault.open(file: repo.readBackup(try #require(kept.last)), password: "original")
    }

    @Test func localChangesAreAlwaysNewerThanWhatTheyReplace() {
        let now = Date(unixMilliseconds: 1_800_000_000_000)
        let future = Date(unixMilliseconds: 1_900_000_000_000)
        #expect(VaultPayload.stamp(after: nil, now: now) == now)
        #expect(VaultPayload.stamp(after: Date(unixMilliseconds: 1), now: now) == now)
        #expect(VaultPayload.stamp(after: future, now: now) == Date(unixMilliseconds: 1_900_000_000_001))
        #expect(VaultPayload.stamp(after: now, now: now) == Date(unixMilliseconds: 1_800_000_000_001))
        let max = Date(unixMilliseconds: Date.maximumTimestamp)
        #expect(VaultPayload.stamp(after: max, now: now) == max)

        var payload = VaultPayload(vaultID: UUID())
        var record = sampleLogin()
        payload.upsert(record, now: now)
        payload.records[0].modifiedAt = future  // e.g. merged from a device whose clock was ahead
        record.title = "Edited"
        payload.upsert(record, now: now)
        #expect(payload.records[0].modifiedAt > future)
        payload.trash(record.id, now: now)
        payload.restore(record.id, now: now)
        payload.purge(record.id, now: now)
        #expect(payload.records[0].modifiedAt == Date(unixMilliseconds: 1_900_000_000_004))
    }

    @Test func oddSettingsAreClampedToTheOfferedRange() throws {
        func settings(_ json: String) throws -> VaultSettings { try JSONDecoder().decode(VaultSettings.self, from: Data(json.utf8)) }
        let tooLow = try settings(#"{"autoLockSeconds":0,"clipboardClearSeconds":-5}"#)
        #expect(tooLow.autoLockSeconds == VaultSettings.autoLockChoices.min())
        #expect(tooLow.clipboardClearSeconds == VaultSettings.clipboardClearChoices.min())
        let tooHigh = try settings(#"{"autoLockSeconds":1000000000,"clipboardClearSeconds":99999}"#)
        #expect(tooHigh.autoLockSeconds == VaultSettings.autoLockChoices.max())
        #expect(tooHigh.clipboardClearSeconds == VaultSettings.clipboardClearChoices.max())
        #expect(try settings(#"{"autoLockSeconds":600}"#).autoLockSeconds == 600)
    }

    @Test func malformedPayloadsAreRejected() throws {
        let id = UUID().uuidString
        let base = #"{"schemaVersion":1,"vaultId":"\#(id)","createdAt":1,"records":[]}"#
        _ = try VaultPayload.decode(Data(base.utf8))
        #expect(throws: VaultError.payloadCorrupted) {
            try VaultPayload.decode(Data(base.replacingOccurrences(of: #""schemaVersion":1"#, with: #""schemaVersion":0"#).utf8))
        }
        let field = #"{"id":"6A1B6A1B-6A1B-4A1B-8A1B-6A1B6A1B6A1B","label":"x","kind":"text","value":"fake"}"#
        let record = #"{"id":"0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B","templateId":"note","templateVersion":1,"title":"t","customFields":[\#(field),\#(field)],"createdAt":1,"modifiedAt":1}"#
        #expect(throws: VaultError.payloadCorrupted) {
            try VaultPayload.decode(Data(base.replacingOccurrences(of: #""records":[]"#, with: #""records":[\#(record)]"#).utf8))
        }
    }

    @Test func cardNumbersKeepOnlyASCIIDigits() {
        #expect(CardNumber.digits("4111 1111-1111 ²½① 1111") == "4111111111111111")
        var card = Record(template: Templates.card, title: "Card", fields: [Templates.FieldID.number: "- -"])
        card = card.normalizedForSave()
        #expect(card.fields[Templates.FieldID.number] == nil)  // nothing left: dropped, not stored empty
    }

    @Test func aTimeoutIsReportedAsATimeoutEvenIfCancellationCausesAnotherError() async {
        let cancelled = Flag()
        await #expect(throws: SyncError.timedOut) {
            try await withTimeout(.milliseconds(50), onTimeout: { cancelled.set() }) {
                while !cancelled.isSet { try? await Task.sleep(for: .milliseconds(5)) }
                throw SyncError.connectionClosed  // what a cancelled connection reports
            }
        }
    }

    @Test func peersWithTheSameAdvertisementAtDifferentAddressesAreDistinct() {
        let advertisement = SyncAdvertisement.pairing(instance: "abcd1234ef56", kind: "Mac")
        let a = SyncBrowser.Peer(endpoint: .hostPort(host: "192.0.2.1", port: 1000), advertisement: advertisement)
        let b = SyncBrowser.Peer(endpoint: .hostPort(host: "192.0.2.2", port: 1000), advertisement: advertisement)
        #expect(a.id != b.id)
        #expect(a.displayName == b.displayName)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
