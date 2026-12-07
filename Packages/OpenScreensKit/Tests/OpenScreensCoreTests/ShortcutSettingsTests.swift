import Foundation
import Testing
@testable import OpenScreensCore

@Suite("Shortcuts sent to the remote computer")
struct ShortcutSettingsTests {

    /// ⌘Tab and ⌘Space stay this Mac's unless asked for: most people switch
    /// apps with the pointer wherever it happens to be.
    @Test func theMacKeepsItsOwnShortcutsUnlessAskedNotTo() {
        let settings = ConnectionSettings()
        #expect(settings.captureSystemShortcuts)
        #expect(!settings.captureSystemHotKeys)
    }

    @Test func settingsSavedBeforeThereWasAChoiceLeaveThemToTheMac() throws {
        let decoded = try JSONDecoder().decode(
            ConnectionSettings.self, from: Data(#"{"captureSystemShortcuts":true}"#.utf8))
        #expect(decoded.captureSystemShortcuts)
        #expect(!decoded.captureSystemHotKeys)
    }

    @Test func theChoiceIsKept() throws {
        var settings = ConnectionSettings()
        settings.captureSystemHotKeys = true
        let decoded = try JSONDecoder().decode(ConnectionSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.captureSystemHotKeys)
    }
}
