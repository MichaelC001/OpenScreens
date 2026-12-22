#if os(macOS)
import AppKit
import IOKit.pwr_mgt
import Testing
@testable import OpenScreensUI

/// The switch that keeps a device awake while it is connected was read on
/// iPhone and iPad only.
@Suite(.serialized)
struct DisplayWakefulnessTests {

    /// Whether the system is keeping the display awake for this process.
    private var displayIsHeld: Bool {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let all = result?.takeRetainedValue() as? [Int: [[String: Any]]] else { return false }
        return (all[Int(ProcessInfo.processInfo.processIdentifier)] ?? []).contains {
            $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep
        }
    }

    @Test func theDisplayIsHeldOnlyWhileARemoteScreenCanBeSeen() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var isSeen = true
        let view = DisplayWakefulnessView()
        view.canBeSeen = { _ in isSeen }

        view.isWanted = true
        #expect(!displayIsHeld)
        window.contentView?.addSubview(view)
        #expect(displayIsHeld)

        // Minimised, or behind another window.
        isSeen = false
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!displayIsHeld)
        isSeen = true
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(displayIsHeld)

        // The connection was lost, or the switch turned off.
        view.isWanted = false
        #expect(!displayIsHeld)
        view.isWanted = true
        #expect(displayIsHeld)

        // The window is closed.
        view.removeFromSuperview()
        #expect(!displayIsHeld)
    }
}
#endif
