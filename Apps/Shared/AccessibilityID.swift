/// Accessibility identifiers for controls that UI tests drive. Shared by the apps and the UI
/// test target, so renaming a label in the UI doesn't break the tests.
enum AccessibilityID {
    static let createPassword = "create.password"
    static let createConfirmation = "create.confirmation"
    static let createAcknowledge = "create.acknowledge"
    static let createSubmit = "create.submit"
    static let unlockPassword = "unlock.password"
    static let unlockSubmit = "unlock.submit"
    static let editTitle = "edit.title"
    static let settingsChangePassword = "settings.changePassword"
    static let changeCurrent = "change.current"
    static let changeNew = "change.new"
    static let changeConfirmation = "change.confirmation"
}
