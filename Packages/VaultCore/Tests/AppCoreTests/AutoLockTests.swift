import AppCore
import Testing
import VaultCore

@Suite struct AutoLockTests {
    @Test func locksOnceTheIntervalPassesWithoutActivity() async throws {
        let device = try await TestDevice.withVault()
        let interval = Duration.seconds(device.model.settings.autoLockSeconds)

        device.clock.advance(by: interval - .seconds(1))
        device.model.checkInactivity()
        #expect(device.model.phase == .unlocked)

        device.clock.advance(by: .seconds(1))
        device.model.checkInactivity()
        #expect(device.model.phase == .locked)
    }

    @Test func activityPostponesLocking() async throws {
        let device = try await TestDevice.withVault()
        let interval = Duration.seconds(device.model.settings.autoLockSeconds)

        device.clock.advance(by: interval - .seconds(10))
        device.model.noteActivity()
        device.clock.advance(by: interval - .seconds(10))
        device.model.checkInactivity()
        #expect(device.model.phase == .unlocked)
    }

    @Test func usesTheIntervalFromSettings() async throws {
        let device = try await TestDevice.withVault()
        device.model.updateSettings { $0.autoLockSeconds = 60 }

        device.clock.advance(by: .seconds(60))
        device.model.checkInactivity()
        #expect(device.model.phase == .locked)
    }

    @Test func thePeriodicCheckLocksWithoutAnyInput() async throws {
        let device = try await TestDevice.withVault()
        device.clock.advance(by: .seconds(device.model.settings.autoLockSeconds))

        await device.sleeper.wakeOnceWaiting(atLeast: AppModel.inactivityCheckInterval)

        #expect(await eventually { device.model.phase == .locked })
    }

    @Test func thePeriodicCheckStopsWhenLocked() async throws {
        let device = try await TestDevice.withVault()
        #expect(await eventually { device.sleeper.pending.contains(AppModel.inactivityCheckInterval) })
        device.model.lock()
        #expect(await eventually { !device.sleeper.pending.contains(AppModel.inactivityCheckInterval) })
    }

    @Test func unlockingStartsAFreshInterval() async throws {
        let device = try await TestDevice.withVault()
        device.model.lock()
        device.clock.advance(by: .seconds(3600))

        try await device.model.unlock(password: defaultPassword)
        device.model.checkInactivity()

        #expect(device.model.phase == .unlocked)
    }
}
