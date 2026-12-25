#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// Says whether the window this is in can be seen, now and each time that
    /// changes. One that is closed, minimised, covered or in another space
    /// cannot, and neither can those of an app that is hidden.
    func onWindowVisibilityChange(_ action: @escaping (_ canBeSeen: Bool) -> Void) -> some View {
        background(WindowVisibility(action: action))
    }

    /// Says whether the window this is in fills the screen, now and each time
    /// that changes.
    func onWindowFullScreenChange(_ action: @escaping (_ isFullScreen: Bool) -> Void) -> some View {
        background(WindowFullScreen(action: action))
    }
}

private struct WindowFullScreen: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> WindowFullScreenReportingView {
        WindowFullScreenReportingView()
    }

    func updateNSView(_ view: WindowFullScreenReportingView, context: Context) {
        view.action = action
    }
}

final class WindowFullScreenReportingView: NSView {
    var action: ((Bool) -> Void)?

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(fullScreenDidChange), name: name, object: window)
        }
        // Not while the view is being put there.
        Task { [weak self] in self?.fullScreenDidChange() }
    }

    @objc private func fullScreenDidChange() {
        action?(window?.styleMask.contains(.fullScreen) ?? false)
    }
}

private struct WindowVisibility: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> WindowVisibilityReportingView {
        WindowVisibilityReportingView()
    }

    func updateNSView(_ view: WindowVisibilityReportingView, context: Context) {
        view.action = action
    }
}

final class WindowVisibilityReportingView: WindowVisibilityView {
    var action: ((Bool) -> Void)? {
        didSet { report() }
    }
    private var lastReported: Bool?

    override func windowVisibilityMayHaveChanged() {
        report()
    }

    private func report() {
        let isSeen = windowCanBeSeen
        guard let action, lastReported != isSeen else { return }
        lastReported = isSeen
        action(isSeen)
    }
}

/// A view that keeps an eye on whether the window it is in can be seen.
class WindowVisibilityView: NSView {
    /// Whether a window can be seen. Tests have windows that never are.
    var canBeSeen: (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }

    final var windowCanBeSeen: Bool {
        window.map(canBeSeen) ?? false
    }

    /// Called when the view has another window, or the system says that more
    /// or less of the one it has can be seen.
    func windowVisibilityMayHaveChanged() {}

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionStateDidChange),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        windowVisibilityMayHaveChanged()
    }

    @objc private func occlusionStateDidChange() {
        windowVisibilityMayHaveChanged()
    }
}
#endif
