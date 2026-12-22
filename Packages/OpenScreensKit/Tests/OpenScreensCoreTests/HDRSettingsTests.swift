import Foundation
import Testing
@testable import OpenScreensCore

@Suite struct HDRSettingsTests {
    @Test func switchingDisplayModesPreservesTheHDRPreference() {
        var settings = ConnectionSettings()
        settings.prefersHDR = true
        settings.resolution = .remote
        #expect(!settings.requestsHDR)
        settings.resolution = .matchWindow
        settings.displays = .allCombined
        #expect(!settings.requestsHDR)
        settings.displays = .single
        #expect(settings.requestsHDR)
    }

    @Test func hdrIsOptInAndOnlyRequestedForOneVirtualDisplay() throws {
        var settings = try JSONDecoder().decode(ConnectionSettings.self, from: Data("{}".utf8))
        #expect(!settings.prefersHDR)
        #expect(!settings.requestsHDR)
        settings.prefersHDR = true
        #expect(settings.requestsHDR)
        settings.displays = .twoVirtual
        #expect(!settings.requestsHDR)
        settings.displays = .single
        settings.quality = .standard
        #expect(!settings.requestsHDR)
        settings.quality = .highPerformance
        let saved = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(ConnectionSettings.self, from: saved)
        #expect(restored.requestsHDR)
        settings.prefersHDR = false
        #expect(try savedHDR(in: settings) == false)
    }

    /// What nobody has chosen is not said, so that it is not taken for an
    /// answer on a device where somebody has.
    @Test func whatNobodyHasChosenIsLeftOut() throws {
        var settings = ConnectionSettings()
        #expect(try savedHDR(in: settings) == nil)
        settings.prefersHDR = false
        #expect(try savedHDR(in: settings) == nil)
        settings.prefersHDR = true
        #expect(try savedHDR(in: settings) == true)
    }

    private func savedHDR(in settings: ConnectionSettings) throws -> Bool? {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))
        return try #require(object as? [String: Any])["hdr"] as? Bool
    }
}
