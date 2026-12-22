#if os(macOS)
import AppKit
import Foundation
@testable import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// When the list of Tailscale devices is kept up to date.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TailscalePollingTests {

    /// Counts how often it is asked.
    private actor Source: TailscaleSource {
        private(set) var count = 0

        func devices() -> [TailscaleDevice] {
            count += 1
            return []
        }
    }

    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    /// It was asked for every minute until the app was quit, from the first
    /// time the library was on screen.
    @Test func devicesAreAskedForOnlyWhileTheLibraryCanBeSeen() async throws {
        let source = Source()
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { source }))
        defer { model.resignActive() }
        model.settings.showsNearbyComputers = false
        model.becomeActive()
        #expect(await waitUntil { await source.count > 0 })
        #expect(model.tailscale.refreshesByItself)

        // Closed, or behind a session.
        model.isLibraryVisible = false
        #expect(!model.tailscale.refreshesByItself)
        // The app came to the front, but not the library.
        model.becomeActive()
        #expect(!model.tailscale.refreshesByItself)
        #expect(await waitUntil { !model.tailscale.isRefreshing })
        let count = await source.count

        // Brought up to date as soon as it is looked at again.
        model.isLibraryVisible = true
        #expect(model.tailscale.refreshesByItself)
        #expect(await waitUntil { await source.count > count })
    }

    @Test func aWindowSaysWhetherItCanBeSeen() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var isSeen = true
        var reports: [Bool] = []
        let view = WindowVisibilityReportingView()
        view.canBeSeen = { _ in isSeen }
        func systemSaysSo() {
            NotificationCenter.default.post(
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        window.contentView?.addSubview(view)
        view.action = { reports.append($0) }
        #expect(reports == [true])

        // Once for each change, however often the system says so.
        isSeen = false
        systemSaysSo()
        systemSaysSo()
        #expect(reports == [true, false])
        isSeen = true
        systemSaysSo()
        #expect(reports == [true, false, true])

        view.removeFromSuperview()
        #expect(reports == [true, false, true, false])
    }
}
#endif
