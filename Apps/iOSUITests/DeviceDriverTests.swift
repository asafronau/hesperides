import XCTest

/// Drives the iOS app end to end (on a device or simulator) for manual sync testing against
/// the Mac's `-uiDemoSyncHost` mode, on a throwaway vault with fake data. Parameters come from the
/// environment; with xcodebuild, prefix them with `TEST_RUNNER_`:
///   HESPERIDES_UITEST_DEVICE     set to anything to run these tests
///   HESPERIDES_UITEST_PASSWORD   master password of the test vault (default "demo password")
///   HESPERIDES_UITEST_CODE       pairing code shown on the Mac (testJoin)
///   HESPERIDES_UITEST_PEER       prefix of the peer's name (default "Mac")
///   HESPERIDES_UITEST_ADD        title of a note to add before syncing (testSync)
///   HESPERIDES_UITEST_EXPECT     titles expected after syncing, separated by "|"
///   HESPERIDES_UITEST_INSPECT    title of an item whose dates are printed (testSync)
/// Test methods are main-actor isolated (XCUIApplication is); the class itself cannot be,
/// because XCTestCase's initializers are nonisolated.
final class DeviceDriverTests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var password: String { env["HESPERIDES_UITEST_PASSWORD"] ?? "demo password" }
    private var peerPrefix: String { env["HESPERIDES_UITEST_PEER"] ?? "Mac" }

    /// Manual tool: runs only when `HESPERIDES_UITEST_DEVICE` is set. The app runs on a
    /// throwaway vault (`-uiTesting`, vault "device-driver"), never on the real one.
    @MainActor private func start() throws {
        try XCTSkipUnless(env["HESPERIDES_UITEST_DEVICE"] != nil, "Manual device driver; set TEST_RUNNER_HESPERIDES_UITEST_DEVICE=1 to run it.")
        continueAfterFailure = false
        app.launchArguments = ["-uiTesting"]
        app.launchEnvironment["HESPERIDES_UITEST_VAULT"] = "device-driver"
        app.launch()
    }

    /// Replaces the device's vault with the one offered by the peer, then unlocks it.
    @MainActor func testJoin() throws {
        try start()
        let code = try XCTUnwrap(env["HESPERIDES_UITEST_CODE"], "set HESPERIDES_UITEST_CODE")
        let entry = app.buttons["Set Up from Another Device…"].exists
            ? app.buttons["Set Up from Another Device…"]
            : app.buttons["Replace with Vault from Another Device…"]
        tap(entry)
        tap(peerButton())
        let field = app.textFields["XXXX-XXXX-XXXX"]
        tap(field)
        field.typeText(code)
        snapshot("join-filled")
        tap(app.buttons["Receive"])
        XCTAssert(app.secureTextFields["Master password"].waitForExistence(timeout: 30), "vault not received\n\(app.debugDescription)")
        unlock()
        snapshot("join-unlocked")
        print("UITEST titles: \(visibleTitles())")
    }

    /// Unlocks, optionally adds a note, syncs with the peer and checks the expected titles.
    @MainActor func testSync() throws {
        try start()
        unlock()
        showAllItems()
        if let title = env["HESPERIDES_UITEST_ADD"] {
            tap(app.buttons["New Item"])
            tap(app.buttons["Note"])
            let field = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Title (required)'")).firstMatch
            tap(field)
            field.typeText(title)
            tap(app.buttons["Save"])
            XCTAssert(app.staticTexts[title].waitForExistence(timeout: 5))
            showAllItems()
        }
        tap(app.buttons["More"])
        tap(app.buttons["Sync"])
        tap(peerButton())
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Synced with' OR label BEGINSWITH 'Up to date with'")).firstMatch
        let failed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'failed' OR label CONTAINS 'Could not'")).firstMatch
        let deadline = Date().addingTimeInterval(30)
        while !done.exists && !failed.exists && Date() < deadline { usleep(250_000) }
        snapshot("sync-result")
        XCTAssert(done.exists, "sync did not finish\n\(app.debugDescription)")
        print("UITEST sync: \(done.label)")
        tap(app.buttons["Done"].exists ? app.buttons["Done"] : app.buttons["Cancel"])
        showAllItems()
        let titles = visibleTitles()
        print("UITEST titles: \(titles)")
        for expected in (env["HESPERIDES_UITEST_EXPECT"] ?? "").split(separator: "|").map(String.init) {
            XCTAssert(app.staticTexts[expected].waitForExistence(timeout: 5), "missing \(expected); have \(titles)")
        }
        if let inspect = env["HESPERIDES_UITEST_INSPECT"] {
            tap(app.staticTexts[inspect])
            for label in ["Added", "Last modified", "Password changed"] {
                let row = app.staticTexts[label]
                guard row.waitForExistence(timeout: 3) else { continue }
                let value = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' at '")).allElementsBoundByIndex
                    .first { abs($0.frame.midY - row.frame.midY) < 8 }?.label ?? "?"
                print("UITEST \(inspect) \(label): \(value)")
            }
            snapshot("inspect")
        }
    }

    /// Unlocks and screenshots the main screens (list, detail, editor, generator).
    @MainActor func testScreens() throws {
        try start()
        unlock()
        showAllItems()
        snapshot("list")
        let first = app.cells.firstMatch
        tap(first)
        snapshot("detail")
        tap(app.buttons["Edit"])
        snapshot("edit")
        tap(app.buttons["Cancel"])
        tap(app.buttons["Back"].exists ? app.buttons["Back"] : app.buttons["All Items"])
        tap(app.buttons["More"])
        tap(app.buttons["Password Generator"])
        snapshot("generator")
        tap(app.buttons["Done"])
    }

    // MARK: - Helpers

    @MainActor private func unlock() {
        let field = app.secureTextFields["Master password"]
        guard field.waitForExistence(timeout: 10) else { return }  // already unlocked
        tap(field)
        field.typeText(password)
        tap(app.buttons["Unlock"])
        XCTAssert(field.waitForNonExistence(timeout: 30), "unlock failed\n\(app.debugDescription)")
    }

    /// On iPhone the split view may start on the sidebar.
    @MainActor private func showAllItems() {
        let allItems = app.buttons["All Items"]
        if !app.buttons["New Item"].waitForExistence(timeout: 2), allItems.exists { allItems.tap() }
        XCTAssert(app.buttons["New Item"].waitForExistence(timeout: 5), "item list not shown\n\(app.debugDescription)")
    }

    @MainActor private func peerButton() -> XCUIElement {
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", peerPrefix)).firstMatch
        XCTAssert(peer.waitForExistence(timeout: 20), "no peer named \(peerPrefix)…\n\(app.debugDescription)")
        return peer
    }

    @MainActor private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: 10), "missing \(element)\n\(app.debugDescription)", file: file, line: line)
        element.tap()
    }

    @MainActor private func visibleTitles() -> [String] {
        app.cells.allElementsBoundByIndex.compactMap { $0.staticTexts.firstMatch.exists ? $0.staticTexts.firstMatch.label : nil }
    }

    @MainActor private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
