import AppCore
import CryptoKit
import Foundation
import Network
import Testing
import VaultCore

/// Sync and pairing between simulated devices over real TLS on loopback (no Bonjour).
@Suite(.serialized) struct SyncCoordinatorTests {
    /// Two devices holding the same vault, on one simulated network.
    func pairedDevices() async throws -> (mac: TestDevice, phone: TestDevice) {
        let network = LoopbackNetwork()
        let mac = try await TestDevice.withVault(name: "Test Mac", kind: "Mac", network: network)
        let phone = TestDevice(name: "Test iPhone", kind: "iPhone", network: network)
        try phone.model.replaceVault(with: mac.model.sealedVault())
        try await phone.model.unlock(password: defaultPassword)
        return (mac, phone)
    }

    func firstPeer(of device: TestDevice) async throws -> SyncBrowser.Peer {
        #expect(await eventually { !device.model.sync.peers.isEmpty })
        return try #require(device.model.sync.peers.first)
    }

    @Test func devicesWithTheSameVaultSyncBothWays() async throws {
        let (mac, phone) = try await pairedDevices()
        try mac.add(login("On the Mac"))
        try phone.add(login("On the phone"))
        mac.model.sync.startSync()
        phone.model.sync.startSync()

        await phone.model.sync.sync(with: try firstPeer(of: phone))

        #expect(phone.model.sync.status == .succeeded("Synced with Test Mac: 1 item updated."))
        #expect(await eventually { mac.model.sync.status == .succeeded("Synced with Test iPhone: 1 item updated.") })
        #expect(mac.activeTitles == ["On the Mac", "On the phone"])
        #expect(phone.activeTitles == ["On the Mac", "On the phone"])
        // Timestamps travel unchanged.
        #expect(Set(mac.model.payload!.records) == Set(phone.model.payload!.records))
    }

    @Test func syncingAgainReportsUpToDate() async throws {
        let (mac, phone) = try await pairedDevices()
        mac.model.sync.startSync()
        phone.model.sync.startSync()
        let peer = try await firstPeer(of: phone)
        await phone.model.sync.sync(with: peer)
        await phone.model.sync.sync(with: peer)
        #expect(phone.model.sync.status == .succeeded("Up to date with Test Mac."))
    }

    @Test func devicesOnlySeeDevicesWithTheSameVault() async throws {
        let network = LoopbackNetwork()
        let mine = try await TestDevice.withVault(network: network)
        let stranger = try await TestDevice.withVault(network: network)
        mine.model.sync.startSync()
        stranger.model.sync.startSync()
        #expect(await eventually { network.advertisedPeers.count == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(mine.model.sync.peers.isEmpty)
        #expect(stranger.model.sync.peers.isEmpty)
    }

    @Test func eachSessionAdvertisesANewDeviceID() async throws {
        let (mac, phone) = try await pairedDevices()
        phone.model.sync.startSync()
        mac.model.sync.startSync()
        let first = try await firstPeer(of: phone).advertisement.instance
        mac.model.sync.startSync()
        #expect(await eventually { phone.model.sync.peers.first.map { $0.advertisement.instance != first } ?? false })
    }

    @Test func strangersFailingTheHandshakeDoNotChangeTheStatus() async throws {
        let network = LoopbackNetwork()
        let device = try await TestDevice.withVault(network: network)
        device.model.sync.startSync()
        #expect(await eventually { !network.advertisedPeers.isEmpty })
        let endpoint = try #require(network.advertisedPeers.first).endpoint

        let stranger = SyncConnection(endpoint: endpoint, psk: SymmetricKey(size: .bits256))
        await #expect(throws: (any Error).self) { try await stranger.open(timeout: .seconds(5)) }
        stranger.close()

        try await Task.sleep(for: .milliseconds(200))
        #expect(device.model.sync.status == .idle)
    }

    @Test func lockingStopsSync() async throws {
        let network = LoopbackNetwork()
        let device = try await TestDevice.withVault(network: network)
        device.model.sync.startSync()
        #expect(await eventually { !network.advertisedPeers.isEmpty })
        device.model.lock()
        #expect(network.advertisedPeers.isEmpty)
        #expect(device.model.sync.status == .idle)
    }

    // MARK: Pairing

    /// An existing device offering pairing, and a new device looking for offers.
    func pairingDevices() async throws -> (offering: TestDevice, joining: TestDevice, code: String, peer: SyncBrowser.Peer) {
        let network = LoopbackNetwork()
        let offering = try await TestDevice.withVault(name: "Test Mac", kind: "Mac", network: network)
        try offering.add(login("Bank"))
        let joining = TestDevice(name: "Test iPhone", kind: "iPhone", network: network)
        offering.model.sync.startPairingOffer()
        let code = try #require(offering.model.sync.pairingCode)
        joining.model.sync.startLookingForPairingOffers()
        return (offering, joining, code, try await firstPeer(of: joining))
    }

    @Test func pairingSendsTheVaultToTheDeviceWithTheCode() async throws {
        let (offering, joining, code, peer) = try await pairingDevices()

        #expect(await joining.model.sync.join(peer, code: code))

        #expect(joining.model.phase == .locked)
        try await joining.model.unlock(password: defaultPassword)
        #expect(joining.activeTitles == ["Bank"])
        #expect(await eventually { offering.model.sync.status == .succeeded("Sent the vault to Test iPhone. Unlock it there with your master password.") })
        #expect(offering.model.sync.pairingCode == nil)  // single use
    }

    @Test func theCodeCanBeTypedCasuallyAndWithLookAlikes() async throws {
        let (offering, joining, code, peer) = try await pairingDevices()
        let casual = code.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
        let ok = await joining.model.sync.join(peer, code: casual)
        #expect(ok, "code \(code) typed as \(casual): \(joining.model.sync.status), offer: \(offering.model.sync.status) failures \(offering.model.sync.pairingFailures)")
    }

    @Test func anIncompleteCodeIsRejectedWithoutConnecting() async throws {
        let (offering, joining, _, peer) = try await pairingDevices()
        #expect(await joining.model.sync.join(peer, code: "ABCD-EF") == false)
        #expect(joining.model.sync.status == .failed("Enter the full code shown on the other device."))
        #expect(offering.model.sync.pairingFailures == 0)
    }

    @Test func wrongCodesAreCountedAndEventuallyStopTheOffer() async throws {
        let (offering, joining, code, peer) = try await pairingDevices()
        let wrong = code.first == "A" ? "BBBB-BBBB-BBBB" : "AAAA-AAAA-AAAA"

        #expect(await joining.model.sync.join(peer, code: wrong) == false)
        #expect(joining.model.sync.status == .failed("Wrong code, or the other device stopped offering its vault."))
        #expect(await eventually { offering.model.sync.pairingFailures == 1 })
        #expect(offering.model.sync.pairingCode == code)  // still on offer

        for _ in 2...SyncCoordinator.maxPairingFailures {
            _ = await joining.model.sync.join(peer, code: wrong)
        }
        #expect(await eventually { offering.model.sync.pairingCode == nil })
        guard case .failed(let message) = offering.model.sync.status else { Issue.record("not stopped"); return }
        #expect(message.hasPrefix("Pairing stopped after \(SyncCoordinator.maxPairingFailures) wrong codes."))
        #expect(joining.model.phase == .needsSetup)
    }

    @Test func theOfferExpires() async throws {
        let (offering, joining, code, peer) = try await pairingDevices()
        #expect(await eventually { offering.sleeper.pending.contains(SyncCoordinator.pairingWindow) })

        await offering.sleeper.wakeOnceWaiting(atLeast: SyncCoordinator.pairingWindow)

        #expect(await eventually { offering.model.sync.pairingCode == nil })
        #expect(offering.model.sync.status == .failed("The pairing code expired. Start again to get a new one."))
        #expect(await joining.model.sync.join(peer, code: code) == false)
    }

    @Test func anOldCodeStopsWorkingWhenANewOfferStarts() async throws {
        let (offering, joining, oldCode, oldPeer) = try await pairingDevices()
        offering.model.sync.startPairingOffer()
        let newCode = try #require(offering.model.sync.pairingCode)
        #expect(newCode != oldCode)

        #expect(await joining.model.sync.join(oldPeer, code: oldCode) == false)

        joining.model.sync.startLookingForPairingOffers()
        let newPeer = try await firstPeer(of: joining)
        #expect(await joining.model.sync.join(newPeer, code: newCode))
    }

    @Test func lockingTheOfferingDeviceWithdrawsTheOffer() async throws {
        let (offering, joining, code, peer) = try await pairingDevices()
        offering.model.lock()
        #expect(offering.model.sync.pairingCode == nil)
        #expect(await joining.model.sync.join(peer, code: code) == false)
        #expect(joining.model.phase == .needsSetup)
    }
}
