#if os(macOS)
import AppKit

/// What the Mac app does when it is told to quit.
///
/// Quitting closes the sessions that are open as closing their windows does,
/// and AppKit does not: it takes the windows down with the app and tells
/// nobody. A Mac that is to be locked when the session ends has to be sent
/// the keys for that first, and one that has been told a key is down has to
/// be told it is not. Files that were being copied leave partial ones behind
/// that are to be removed. The app stays for as long as that takes.
public final class OpenScreensAppDelegate: NSObject, NSApplicationDelegate {
    /// The longest the app stays for it, in seconds.
    private static let patience: TimeInterval = 1

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let last = AppModel.shared.sessions.closeAll() + AppModel.shared.closeFileBrowsers()
        guard !last.isEmpty else { return .terminateNow }
        Self.wait(for: last, atMost: Self.patience) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Said here and not by a window: any of them may have been closed.
    public func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.resignActive()
    }

    /// Calls `answer`, once, when everything in `last` is over, or `limit`
    /// is: quitting must not depend on a computer that is gone.
    ///
    /// A timer keeps the time, and not another task. AppKit waits for the
    /// answer in a run loop of its own, inside whatever asked the app to
    /// quit. When that was a task, it is not over yet and no other gets its
    /// turn on the main actor: the app would never go.
    static func wait(
        for last: [Task<Void, Never>], atMost limit: TimeInterval, then answer: @escaping () -> Void
    ) {
        let answer = Once(answer)
        let timer = Timer(timeInterval: limit, repeats: false) { _ in
            MainActor.assumeIsolated { answer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        Task {
            for task in last { await task.value }
            timer.invalidate()
            answer()
        }
    }

    private final class Once {
        private var action: (() -> Void)?

        init(_ action: @escaping () -> Void) {
            self.action = action
        }

        func callAsFunction() {
            action?()
            action = nil
        }
    }
}
#endif
