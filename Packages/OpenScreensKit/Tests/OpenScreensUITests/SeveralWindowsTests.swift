#if os(iOS)
@testable import OpenScreensCore
import SwiftUI
import Testing
import UIKit
@testable import OpenScreensUI

/// The app in several windows, as an iPad can show it.
///
/// `swift test` runs on the Mac and leaves these out. They run in a
/// simulator, with `xcodebuild test` in this package's folder and the scheme
/// OpenScreensKit-Package.
@Suite(.serialized)
struct SeveralWindowsTests {

    /// What the system tells one of the windows.
    @Observable
    final class Phase {
        var current = ScenePhase.active
    }

    private struct Root: View {
        let model: AppModel
        let phase: Phase

        var body: some View {
            OpenScreensMobileRoot(model: model)
                .environment(\.scenePhase, phase.current)
        }
    }

    /// A second window was opened in front of the first, which is told that
    /// it is in the background. The app locked, there and then, and stopped
    /// looking for computers.
    @Test func aWindowThatLeavesTheScreenIsNotTheAppLeaving() async throws {
        let model = try SessionTesting.model(tailscale: TailscaleDirectory(source: { nil }))
        model.settings.showsNearbyComputers = false
        model.settings.syncsWithICloud = false
        #expect(await SessionTesting.waitUntil { !model.sync.isEnabled }, "the settings are not followed")
        // Turned on while the app is in use, which does not lock it.
        model.settings.requiresAuthentication = true
        let phase = Phase()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1210))
        window.rootViewController = UIHostingController(rootView: Root(model: model, phase: phase))
        window.isHidden = false
        defer {
            window.isHidden = true
            model.resignActive()
        }
        window.layoutIfNeeded()
        #expect(await SessionTesting.waitUntil { model.tailscale.refreshesByItself })
        #expect(!model.isLocked)

        phase.current = .background
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.tailscale.refreshesByItself)
        #expect(!model.isLocked)

        NotificationCenter.default.post(
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(await SessionTesting.waitUntil { !model.tailscale.refreshesByItself })
        #expect(model.isLocked)
    }
}
#endif
