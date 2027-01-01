#if os(macOS)
import AppKit
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// The keyboard of the Mac this runs on, as AppKit hands it to the view that
/// shows the remote screen, against the loopback test server: a PC, which is
/// sent Control for Command.
@Suite(.serialized)
struct RemoteCanvasKeyboardTests {

    /// A connected session shown in a window that is never put on screen.
    private struct Shown {
        let canvas: RemoteCanvasView
        let window: NSWindow
        let session: RemoteSession
        let server: RFBTestServer
        let model: AppModel

        func close() {
            canvas.removeFromSuperview()
            window.close()
            model.sessions.close(session)
            server.stop()
        }

        func flagsChanged(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            canvas.flagsChanged(with: try event(.flagsChanged, "", keyCode, flags))
        }

        func event(
            _ type: NSEvent.EventType, _ characters: String, _ keyCode: UInt16,
            _ flags: NSEvent.ModifierFlags = []
        ) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode))
        }
    }

    private static let shift: UInt16 = 56
    private static let command: UInt16 = 55

    private func show() async throws -> Shown {
        let server = try SessionTesting.server()
        let model = try SessionTesting.model()
        var computer = SessionTesting.computer(port: try await server.start())
        // Whoever runs the tests keeps their clipboard to themselves.
        computer.settings.sharedClipboard = false
        let session = model.sessions.open(model.library.add(computer))
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let canvas = RemoteCanvasView(session: session)
        canvas.frame = NSRect(x: 0, y: 0, width: 640, height: 400)
        window.contentView?.addSubview(canvas)
        try #require(window.makeFirstResponder(canvas))
        return Shown(canvas: canvas, window: window, session: session, server: server, model: model)
    }

    /// Over the remote screen the Mac's shortcuts go to the other computer,
    /// but for the ones the app has for a session, all of them with ⌃⌥⌘.
    /// Those were typed there too, and in full screen, where the pointer is
    /// always over the picture, there was no way to use one.
    @Test func shortcutsForTheSessionItselfAreLeftToTheMenus() async throws {
        let shown = try await show()
        defer { shown.close() }
        shown.canvas.pointerIsInsideForTesting = true
        let own: NSEvent.ModifierFlags = [.control, .option, .command]

        #expect(!shown.canvas.performKeyEquivalent(with: try shown.event(.keyDown, "w", 13, own)))
        #expect(!shown.canvas.performKeyEquivalent(
            with: try shown.event(.keyDown, "s", 1, own.union(.shift))))
        // Any other is the other computer's.
        #expect(shown.canvas.performKeyEquivalent(with: try shown.event(.keyDown, "q", 12, .command)))
        #expect(shown.canvas.performKeyEquivalent(
            with: try shown.event(.keyDown, "e", 14, [.control, .command])))

        #expect(await shown.server.waitForEvents { $0.contains(.key(keysym: 0x65, isDown: false)) })
        #expect(SessionTesting.keys(from: shown.server) == ["+71", "-71", "+65", "-65"])
    }

    /// AppKit does not say when a key is let go of while Command is down. A
    /// key pressed before it is let go of as Command goes down, or it stays
    /// down on the other computer and repeats there.
    @Test func aKeyHeldAsCommandGoesDownIsLetGoOf() async throws {
        let shown = try await show()
        defer { shown.close() }

        shown.canvas.keyDown(with: try shown.event(.keyDown, "a", 0))
        try shown.flagsChanged(Self.command, .command)
        // The key comes up here, and there is no event for it.
        try shown.flagsChanged(Self.command, [])

        #expect(await shown.server.waitForEvents { $0.contains(.key(keysym: Keysym.controlLeft, isDown: false)) })
        #expect(SessionTesting.keys(from: shown.server) == ["+61", "-61", "+ffe3", "-ffe3"])
    }

    /// A modifier can be let go of while the connection is being made again.
    /// That was not taken in, and the next press of it was taken for the
    /// release, so that everything about it was the wrong way round.
    @Test func aModifierLetGoOfWhileReconnectingIsNotTakenToBeHeld() async throws {
        let shown = try await show()
        defer { shown.close() }
        try shown.flagsChanged(Self.shift, .shift)
        #expect(await shown.server.waitForEvents { $0.contains(.key(keysym: Keysym.shiftLeft, isDown: true)) })

        shown.server.clearEvents()
        shown.server.endSessions(announced: false)
        try #require(await SessionTesting.waitUntil {
            if case .reconnecting = shown.session.phase { return true }
            return false
        })
        try shown.flagsChanged(Self.shift, [])
        // What was down when the connection was lost is let go of on the new
        // one before anything else.
        try #require(await shown.server.waitForEvents(timeout: .seconds(15)) {
            $0.contains(.key(keysym: Keysym.shiftLeft, isDown: false))
        })
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(shown.session) })
        shown.server.clearEvents()

        try shown.flagsChanged(Self.shift, .shift)
        shown.canvas.keyDown(with: try shown.event(.keyDown, "A", 0, .shift))
        shown.canvas.keyUp(with: try shown.event(.keyUp, "A", 0, .shift))
        try shown.flagsChanged(Self.shift, [])

        #expect(await shown.server.waitForEvents { $0.contains(.key(keysym: Keysym.shiftLeft, isDown: false)) })
        #expect(SessionTesting.keys(from: shown.server) == ["+ffe1", "+41", "-41", "-ffe1"])
    }
}
#endif
