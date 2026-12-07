#if os(macOS)
import AppKit
import Darwin

/// Sets aside the shortcuts the Mac keeps for itself, ⌘Tab, ⌘Space, Mission
/// Control and screenshots among them, so that they reach OpenScreens as
/// ordinary key presses and can be sent on to the remote computer.
///
/// There is no public way to do this short of an event tap, which needs
/// Accessibility permission. The window server's own switch, which games,
/// virtual machines and other remote-desktop apps use, needs none. It is
/// looked up by name: a Mac without it keeps its shortcuts, as before.
///
/// Shortcuts for accessibility, such as turning VoiceOver on and off, are
/// left alone.
@MainActor
enum SystemHotKeys {
    private typealias ConnectionFunction = @convention(c) () -> Int32
    private typealias SetModeFunction = @convention(c) (Int32, Int32) -> Int32

    private static let connection: ConnectionFunction? =
        function("CGSMainConnectionID") ?? function("_CGSDefaultConnection")
    private static let setMode: SetModeFunction? = function("CGSSetGlobalHotKeyOperatingMode")

    /// The window server's operating modes for its hot keys.
    private static let enabled: Int32 = 0
    private static let disabledExceptForAccessibility: Int32 = 2

    private static func function<T>(_ name: String) -> T? {
        // RTLD_DEFAULT: every image loaded, the window server's among them.
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }

    /// The view that has set them aside, if one has. Only it puts them back,
    /// so a window that stops being key after another has become key cannot
    /// undo what the new one did.
    private static var holder: ObjectIdentifier?
    private static var terminationObserver: (any NSObjectProtocol)?

    /// Whether the Mac can set its shortcuts aside at all.
    static var isAvailable: Bool { connection != nil && setMode != nil }

    /// Sets the shortcuts aside on behalf of `owner`.
    static func setAside(for owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        guard holder != id, let connection, let setMode else { return }
        holder = id
        let result = setMode(connection(), disabledExceptForAccessibility)
        if terminationObserver == nil {
            // The window server puts them back when the app goes, but an app
            // that quits in the middle of a session says so itself.
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { restore() }
            }
        }
        #if DEBUG
        print("automation: system hot keys set aside (\(result))")
        #endif
        _ = result
    }

    /// Gives the shortcuts back to the Mac, if `owner` was the one that set
    /// them aside.
    static func giveBack(from owner: AnyObject) {
        guard holder == ObjectIdentifier(owner) else { return }
        restore()
    }

    private static func restore() {
        guard holder != nil, let connection, let setMode else { return }
        holder = nil
        let result = setMode(connection(), enabled)
        #if DEBUG
        print("automation: system hot keys given back (\(result))")
        #endif
        _ = result
    }
}
#endif
