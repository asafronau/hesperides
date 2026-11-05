import XCTest

/// End-to-end UI tests of the iOS app. Each test starts the app on its own throwaway vault
/// (`-uiTesting`, see Apps/Shared/UITesting.swift), so the real vault is never touched.
/// Controls are found by accessibility identifier (AccessibilityID) or by their role and
/// visible name; nothing depends on layout.
final class AppFlowTests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    private let masterPassword = "fake master password 1"

    // MARK: Flows

    @MainActor func testCreateAddLockAndUnlock() {
        launch(fresh: true)
        createVault()
        addLogin("Example Bank", username: "jane@example.com", password: "fake-P4ss!word")

        // The new item is selected and shown, with the password masked until revealed.
        XCTAssert(app.staticTexts["jane@example.com"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["fake-P4ss!word"].exists)
        app.buttons["Reveal"].firstMatch.tap()
        XCTAssert(app.staticTexts["fake-P4ss!word"].waitForExistence(timeout: 2))

        goBack()
        lock()
        unlock(with: "wrong password")
        XCTAssert(app.staticTexts["Wrong master password."].waitForExistence(timeout: 30))
        unlock(with: masterPassword)
        XCTAssert(app.staticTexts["Example Bank"].waitForExistence(timeout: 30))
    }

    @MainActor func testTheVaultIsStillThereAfterRelaunching() {
        launch(fresh: true)
        createVault()
        addLogin("Kept Item", username: "user@example.com", password: "fake-1")

        launch(fresh: false)
        unlock(with: masterPassword)
        XCTAssert(app.staticTexts["Kept Item"].waitForExistence(timeout: 30))
    }

    @MainActor func testSearchAndFavorites() {
        launch(fresh: true)
        createVault()
        addLogin("Example Bank", username: "bank@example.com", password: "fake-1")
        goBack()
        addLogin("Example Mail", username: "mail@example.com", password: "fake-2")
        app.buttons["Favorite"].firstMatch.tap()
        goBack()

        let search = app.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("bank@")
        XCTAssert(app.staticTexts["Example Bank"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Example Mail"].exists)
        tap(app.buttons["close"])  // ends searching
        XCTAssert(app.staticTexts["Example Mail"].waitForExistence(timeout: 5))

        goBack()  // to the sidebar
        tap(app.staticTexts["Favorites"])
        XCTAssert(app.staticTexts["Example Mail"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Example Bank"].exists)
    }

    @MainActor func testDeleteAndRestore() {
        launch(fresh: true)
        createVault()
        addLogin("Old Account", username: "old@example.com", password: "fake-1")
        goBack()

        tap(app.staticTexts["Old Account"], press: true)
        tap(app.buttons["Delete"])
        XCTAssert(app.staticTexts["Old Account"].waitForNonExistence(timeout: 5))

        goBack()
        tap(app.staticTexts["Recently Deleted"])
        tap(app.staticTexts["Old Account"], press: true)
        tap(app.buttons["Restore"])
        XCTAssert(app.staticTexts["Old Account"].waitForNonExistence(timeout: 5))

        goBack()
        tap(app.staticTexts["All Items"])
        XCTAssert(app.staticTexts["Old Account"].waitForExistence(timeout: 5))
    }

    @MainActor func testGeneratedPasswordFillsTheField() {
        launch(fresh: true)
        createVault()
        tap(app.buttons["New Item"])
        tap(app.buttons["Login"])
        type("Generated", into: app.textFields[AccessibilityID.editTitle])
        tap(app.buttons["Generate password"])
        let generated = app.staticTexts["Generated password"]
        XCTAssert(generated.waitForExistence(timeout: 5))
        let value = generated.value as? String ?? ""
        XCTAssertEqual(value.count, 16)
        tap(app.buttons["Use Password"])
        tap(app.buttons["Save"])

        tap(app.buttons["Reveal"].firstMatch)
        XCTAssert(app.staticTexts[value].waitForExistence(timeout: 2))
    }

    @MainActor func testChangingTheMasterPassword() {
        launch(fresh: true)
        createVault()
        tap(app.buttons["More"])
        tap(app.buttons["Settings"])
        tap(app.buttons[AccessibilityID.settingsChangePassword])
        type(masterPassword, into: app.secureTextFields[AccessibilityID.changeCurrent])
        type("fake new password 2", into: app.secureTextFields[AccessibilityID.changeNew])
        type("fake new password 2", into: app.secureTextFields[AccessibilityID.changeConfirmation])
        tap(app.buttons["Change"])
        XCTAssert(app.buttons["Change"].waitForNonExistence(timeout: 30))
        tap(app.buttons["Done"])

        lock()
        unlock(with: masterPassword)
        XCTAssert(app.staticTexts["Wrong master password."].waitForExistence(timeout: 30))
        unlock(with: "fake new password 2")
        XCTAssert(app.buttons["New Item"].waitForExistence(timeout: 30))
    }

    // MARK: Steps

    /// Starts the app on this test's own vault; `fresh` deletes it first.
    @MainActor private func launch(fresh: Bool, name: String = #function) {
        continueAfterFailure = false
        app.terminate()
        app.launchArguments = ["-uiTesting"] + (fresh ? ["-uiTestingReset"] : [])
        app.launchEnvironment["HESPERIDES_UITEST_VAULT"] = String(name.filter { $0.isLetter || $0.isNumber })
        app.launch()
    }

    @MainActor private func createVault() {
        type(masterPassword, into: app.secureTextFields[AccessibilityID.createPassword])
        type(masterPassword, into: app.secureTextFields[AccessibilityID.createConfirmation])
        let acknowledge = app.switches[AccessibilityID.createAcknowledge]
        XCTAssert(acknowledge.waitForExistence(timeout: 5))
        // Tap the switch itself (the right end), not the long label.
        acknowledge.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        tap(app.buttons[AccessibilityID.createSubmit])
        XCTAssert(app.buttons["New Item"].waitForExistence(timeout: 30), "vault not created\n\(app.debugDescription)")
    }

    /// Adds a login through the editor; afterwards the new item's details are shown.
    @MainActor private func addLogin(_ title: String, username: String, password: String) {
        tap(app.buttons["New Item"])
        tap(app.buttons["Login"])
        type(title, into: app.textFields[AccessibilityID.editTitle])
        type(username, into: app.textFields["Username"])
        type(password, into: app.secureTextFields["Password"])
        tap(app.buttons["Save"])
        XCTAssert(app.staticTexts[title].waitForExistence(timeout: 5), "item not saved\n\(app.debugDescription)")
    }

    @MainActor private func lock() {
        tap(app.buttons["Lock"])
        XCTAssert(app.secureTextFields[AccessibilityID.unlockPassword].waitForExistence(timeout: 5))
    }

    @MainActor private func unlock(with password: String) {
        let field = app.secureTextFields[AccessibilityID.unlockPassword]
        type(password, into: field)
        tap(app.buttons[AccessibilityID.unlockSubmit])
    }

    @MainActor private func goBack() {
        tap(app.navigationBars.buttons["BackButton"].exists ? app.navigationBars.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0))
    }

    @MainActor private func tap(_ element: XCUIElement, press: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(element.waitForExistence(timeout: 10), "missing \(element)\n\(app.debugDescription)", file: file, line: line)
        if press { element.press(forDuration: 1.0) } else { element.tap() }
    }

    @MainActor private func type(_ text: String, into element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        tap(element, file: file, line: line)
        element.typeText(text)
    }
}
