#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// Keeps this Mac's display from going to sleep while `isWanted` and the
    /// window this is in can be seen.
    ///
    /// Watching a remote screen leaves the keyboard and the mouse alone, and
    /// without this the display goes dark in the middle of it. A window that
    /// is minimised, covered or in another space is not being watched, and
    /// the Mac may then sleep as it is set to.
    func keepsDisplayAwake(_ isWanted: Bool) -> some View {
        background(DisplayWakefulness(isWanted: isWanted))
    }
}

private struct DisplayWakefulness: NSViewRepresentable {
    let isWanted: Bool

    func makeNSView(context: Context) -> DisplayWakefulnessView {
        DisplayWakefulnessView()
    }

    func updateNSView(_ view: DisplayWakefulnessView, context: Context) {
        view.isWanted = isWanted
    }
}

final class DisplayWakefulnessView: WindowVisibilityView {
    var isWanted = false {
        didSet { update() }
    }

    /// What the system was told, for as long as it is to hold.
    private var activity: (any NSObjectProtocol)?

    isolated deinit {
        release()
    }

    override func windowVisibilityMayHaveChanged() {
        update()
    }

    private func update() {
        guard isWanted, windowCanBeSeen else {
            release()
            return
        }
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .idleDisplaySleepDisabled, reason: "A remote screen is being shown")
    }

    private func release() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }
}
#endif
