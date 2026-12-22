import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// What the app does as its settings are changed.
@Suite(.timeLimit(.minutes(1)))
struct SettingsFollowingTests {

    /// Never answers, as Tailscale while it waits for its server.
    private actor SilentSource: TailscaleSource {
        private(set) var isAsked = false

        func devices() async throws -> [TailscaleDevice] {
            isAsked = true
            try await Task.sleep(for: .seconds(60))
            return []
        }
    }

    /// A change made while Tailscale was being asked was put into effect
    /// when it had answered, which could take ten seconds.
    @Test func aChangeDoesNotWaitForTailscaleToAnswer() async throws {
        let source = SilentSource()
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { source }))
        defer { model.resignActive() }
        model.isLibraryVisible = false
        #expect(model.sync.isEnabled)

        model.settings.showsNearbyComputers = false
        model.settings.tailnet = "example.com"
        let deadline = ContinuousClock.now + .seconds(20)
        while await !source.isAsked, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await source.isAsked)

        model.settings.syncsWithICloud = false
        #expect(await SessionTesting.waitUntil(timeout: .seconds(5)) { !model.sync.isEnabled })
    }

    /// The first look at the settings was taken for the state the model was
    /// built with, whatever had been changed before it.
    @Test func aChangeMadeAtOnceIsNotMissed() async throws {
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { nil }))
        defer { model.resignActive() }
        #expect(model.sync.isEnabled)
        model.settings.showsNearbyComputers = false
        model.settings.syncsWithICloud = false
        #expect(await SessionTesting.waitUntil(timeout: .seconds(5)) { !model.sync.isEnabled })
    }
}
