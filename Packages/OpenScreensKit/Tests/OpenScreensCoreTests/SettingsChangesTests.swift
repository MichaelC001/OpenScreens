import Foundation
import Testing
@testable import OpenScreensCore

/// Carrying a change over to settings that were themselves changed
/// meanwhile.
struct SettingsChangesTests {

    @Test func onlyWhatChangedIsCarriedOver() {
        let old = ConnectionSettings()
        var new = old
        new.scaling = .fill
        new.preferredDisplayID = 7
        var elsewhere = old
        elsewhere.sharedClipboard = false
        elsewhere.curtainMessage = "Back at nine"

        let result = elsewhere.changed(from: old, to: new)

        var expected = elsewhere
        expected.scaling = .fill
        expected.preferredDisplayID = 7
        #expect(result == expected)
    }

    @Test func whatWasTakenBackIsTakenBack() {
        let old = ConnectionSettings(preferredDisplayID: 7, sharedClipboard: false)
        var new = old
        new.preferredDisplayID = nil
        new.sharedClipboard = true
        var elsewhere = old
        elsewhere.frameRate = 30

        let result = elsewhere.changed(from: old, to: new)

        #expect(result.preferredDisplayID == nil)
        #expect(result.sharedClipboard)
        #expect(result.frameRate == 30)
    }

    /// The answers for the ways a folding phone is held are settings each by
    /// itself, and so are the parts of Windows' look.
    @Test func settingsWithinSettingsAreCarriedOverOneByOne() {
        let old = ConnectionSettings()
        var new = old
        new.postures.folded.touchInput = .touch
        var elsewhere = old
        elsewhere.postures.folded.moreSpace = true
        elsewhere.postures.open.moreSpace = false

        let result = elsewhere.changed(from: old, to: new)

        #expect(result.postures.folded.touchInput == .touch)
        #expect(result.postures.folded.moreSpace == true)
        #expect(result.postures.open.moreSpace == false)
    }

    @Test func aChangeMadeInBothPlacesIsTheOneCarriedOver() {
        let old = ConnectionSettings()
        var new = old
        new.quality = .fullQuality
        var elsewhere = old
        elsewhere.quality = .standard

        #expect(elsewhere.changed(from: old, to: new).quality == .fullQuality)
        // And nothing changed is nothing carried over.
        #expect(elsewhere.changed(from: new, to: new) == elsewhere)
    }

    /// Versions before 1.7.0 do not say whether touches go to the other Mac
    /// as touches. Not saying so is not a change either.
    @Test func whatIsNotSaidStaysUnsaid() throws {
        let unsaid = try JSONDecoder().decode(ConnectionSettings.self, from: Data("{}".utf8))
        var new = unsaid
        new.scaling = .fill
        let result = ConnectionSettings(frameRate: 30).changed(from: unsaid, to: new)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any]
        #expect(saved?["nativeTouch"] == nil)
        #expect(result.scaling == .fill && result.frameRate == 30)
    }
}
