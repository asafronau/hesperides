#if canImport(AppKit)
import AppKit
#endif
import AppCore
import CryptoKit
import Foundation
import Testing
import VaultCore

/// The thin adapters to the system: real clipboard (a private pasteboard, never the user's),
/// device identity, the live dependencies and the Bonjour factories (created, not started).
@Suite struct PlatformAdapterTests {
    #if canImport(AppKit)
    @Test func theMacClipboardKeepsSecretsOnThisMacAndMarksThem() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("org.hesperides.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let pasteboard = SystemPasteboard(board)
        let marker = ClipboardMarker(expiresAt: Date(timeIntervalSince1970: 2_000_000_000))

        pasteboard.writeSecret("fake-P4ss!", marker: marker)

        #expect(board.string(forType: .string) == "fake-P4ss!")
        #expect(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
        #expect(pasteboard.currentMarker == marker)
        let before = pasteboard.changeCount
        pasteboard.clear()
        #expect(pasteboard.changeCount != before)
        #expect(board.string(forType: .string) == nil)
        #expect(pasteboard.currentMarker == nil)
    }

    @Test func anotherAppsCopyHasNoMarker() {
        let board = NSPasteboard(name: NSPasteboard.Name("org.hesperides.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("from another app", forType: .string)
        #expect(SystemPasteboard(board).currentMarker == nil)
    }
    #endif

    @Test func deviceIdentity() {
        let current = DeviceIdentity.current
        #expect(["Mac", "iPhone", "iPad"].contains(current.kind))
        #expect(!current.name.isEmpty)
    }

    @Test func liveDependenciesUseTheGivenDirectory() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "AppCoreTests-live-\(UUID().uuidString)")
        let dependencies = AppDependencies.live(directory: directory)
        #expect(dependencies.repository.directory == directory)
        #expect(dependencies.makeKDF() == nil)  // recommended Argon2 settings
        #expect(dependencies.device == .current)
    }

    @Test func bonjourFactoriesCreateListenersAndBrowsers() throws {
        let network = BonjourSyncNetwork()
        let listener = try network.makeListener(
            psk: SymmetricKey(size: .bits256),
            advertisement: .pairing(instance: SyncAdvertisement.makeInstanceID(), kind: "Mac"),
            onFailure: { _ in }, onConnection: { $0.close() })
        #expect(listener is SyncListener)
        listener.stop()
        let browser = network.makeBrowser(onChange: { _ in }, onFailure: { _ in })
        #expect(browser is SyncBrowser)
        browser.stop()
    }
}
