import AppCore
import Foundation
import Testing
import VaultCore

@Suite struct ClipboardTests {
    @Test func copyPutsTheSecretOnTheClipboardWithAnExpiryAndShowsAToast() async throws {
        let device = try await TestDevice.withVault()
        let clearAfter = device.model.settings.clipboardClearSeconds

        device.model.copy("fake-P4ss!", label: "Password")

        #expect(device.pasteboard.contents == "fake-P4ss!")
        let marker = try #require(device.pasteboard.currentMarker)
        #expect(abs(marker.expiresAt.timeIntervalSinceNow - TimeInterval(clearAfter)) < 5)
        #expect(device.model.presentation.toast == "Password copied. Clears in \(clearAfter) s.")
    }

    @Test func theSecretIsClearedWhenItExpires() async throws {
        let device = try await TestDevice.withVault()
        device.model.copy("fake-P4ss!", label: "Password")

        await device.sleeper.wakeOnceWaiting(atLeast: .seconds(device.model.settings.clipboardClearSeconds))

        #expect(await eventually { device.pasteboard.contents == nil })
    }

    @Test func somethingCopiedLaterByAnotherAppIsLeftAlone() async throws {
        let device = try await TestDevice.withVault()
        device.model.copy("fake-P4ss!", label: "Password")
        device.pasteboard.otherAppCopies("shopping list")

        device.model.lock()

        #expect(device.pasteboard.contents == "shopping list")
    }

    @Test func ourItemIsClearedEvenIfAClipboardManagerRewroteIt() async throws {
        let device = try await TestDevice.withVault()
        device.model.copy("fake-P4ss!", label: "Password")
        device.pasteboard.rewriteKeepingMarker()

        device.model.lock()

        #expect(device.pasteboard.contents == nil)
    }

    @Test func lockingClearsTheSecretImmediately() async throws {
        let device = try await TestDevice.withVault()
        device.model.copy("fake-P4ss!", label: "Password")
        device.model.lock()
        #expect(device.pasteboard.contents == nil)
    }

    @Test func aNewCopyRestartsTheTimer() async throws {
        let device = try await TestDevice.withVault()
        device.model.copy("first", label: "Password")
        device.model.copy("second", label: "Username")
        let clearAfter = Duration.seconds(device.model.settings.clipboardClearSeconds)
        // Only the second copy's timer is still waiting.
        #expect(await eventually { device.sleeper.pending.filter { $0 == clearAfter }.count == 1 })

        await device.sleeper.wakeOnceWaiting(atLeast: clearAfter)

        #expect(await eventually { device.pasteboard.contents == nil })
    }

    @Test func anExpiredSecretLeftByAnEarlierRunIsClearedAtLaunchAndActivation() async throws {
        let device = try await TestDevice.withVault()
        device.pasteboard.writeSecret("left over", marker: ClipboardMarker(expiresAt: Date().addingTimeInterval(-1)))
        device.model.clearExpiredClipboard()
        #expect(device.pasteboard.contents == nil)

        device.pasteboard.writeSecret("still valid", marker: ClipboardMarker(expiresAt: Date().addingTimeInterval(60)))
        device.model.clearExpiredClipboard()
        #expect(device.pasteboard.contents == "still valid")
    }

    @Test func toastsDisappearAndTheLatestWins() async throws {
        let device = try await TestDevice.withVault()
        device.model.showToast("first")
        device.model.showToast("second")
        #expect(device.model.presentation.toast == "second")

        await device.sleeper.wakeOnceWaiting(atLeast: .seconds(2))

        #expect(await eventually { device.model.presentation.toast == nil })
    }
}
