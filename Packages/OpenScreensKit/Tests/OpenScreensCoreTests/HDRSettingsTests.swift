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
        let encoded = try JSONEncoder().encode(settings)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(object?["hdr"] == nil)
    }
}
