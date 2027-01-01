#if os(iOS)
import OpenScreensCore
import RFBTestServer
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import OpenScreensUI

/// Fingers on the picture of the remote screen, against the loopback test
/// server.
///
/// `swift test` runs on the Mac and leaves these out. They run in a
/// simulator, with `xcodebuild test` in this package's folder and the scheme
/// OpenScreensKit-Package.
@Suite(.serialized)
struct RemoteCanvasTouchTests {

    /// A finger held on the picture that goes through what the test says.
    private final class Hold: UILongPressGestureRecognizer {
        private var current = UIGestureRecognizer.State.possible
        override var state: UIGestureRecognizer.State {
            get { current }
            set { current = newValue }
        }
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 100, y: 100) }
    }

    /// Two fingers side by side, carried down the picture as the test says.
    private final class Carry: UIPanGestureRecognizer {
        private var current = UIGestureRecognizer.State.possible
        private var travelled = CGPoint.zero
        var y: CGFloat = 100
        override var state: UIGestureRecognizer.State {
            get { current }
            set { current = newValue }
        }
        override var numberOfTouches: Int { 2 }
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 100, y: y) }
        override func location(ofTouch index: Int, in view: UIView?) -> CGPoint {
            CGPoint(x: index == 0 ? 80 : 120, y: y)
        }
        override func translation(in view: UIView?) -> CGPoint { travelled }
        override func setTranslation(_ translation: CGPoint, in view: UIView?) { travelled = translation }
        func move(by distance: CGFloat) {
            y += distance
            travelled.y += distance
        }
    }

    private struct Shown {
        let canvas: RemoteCanvasView
        let session: RemoteSession
        let server: RFBTestServer
        let model: AppModel

        func close() {
            model.sessions.close(session)
            server.stop()
        }

        func hold(_ hold: Hold, _ state: UIGestureRecognizer.State) {
            hold.state = state
            canvas.perform(NSSelectorFromString("handleHoldDrag:"), with: hold)
        }

        func carry(_ fingers: Carry, _ state: UIGestureRecognizer.State) {
            fingers.state = state
            canvas.perform(NSSelectorFromString("handleTwoFingerPan:"), with: fingers)
        }

        /// The buttons the server is told of with the next movement.
        func buttonsOfTheNextMovement() async throws -> UInt8 {
            server.clearEvents()
            canvas.setPointer(CGPoint(x: 51, y: 52))
            _ = await server.waitForEvents { !Self.movements(in: $0).isEmpty }
            return try #require(Self.movements(in: server.events).last)
        }

        nonisolated private static func movements(in events: [RFBTestServer.Event]) -> [UInt8] {
            events.compactMap { event in
                guard case .pointer(51, 52, let buttons) = event else { return nil }
                return buttons
            }
        }
    }

    private func show() async throws -> Shown {
        let server = try SessionTesting.server()
        let model = try SessionTesting.model()
        var computer = SessionTesting.computer(port: try await server.start())
        computer.settings.sharedClipboard = false
        let session = model.sessions.open(model.library.add(computer))
        let canvas = RemoteCanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        canvas.setNeedsLayout()
        canvas.layoutIfNeeded()
        try #require(await SessionTesting.waitUntil { session.viewport.isReady })
        return Shown(canvas: canvas, session: session, server: server, model: model)
    }

    /// Loses the connection, does something meanwhile, and waits for the
    /// connection to be back.
    private func reconnect(_ shown: Shown, meanwhile: () -> Void) async throws {
        shown.server.endSessions(announced: false)
        try #require(await SessionTesting.waitUntil {
            if case .reconnecting = shown.session.phase { return true }
            return false
        })
        meanwhile()
        try #require(await SessionTesting.waitUntil(timeout: .seconds(15)) { SessionTesting.isUp(shown.session) })
    }

    /// The finger that drags can be lifted while the connection is being made
    /// again. The drag went on after it: every touch from then on dragged.
    @Test func aDragLetGoOfWhileReconnectingIsOver() async throws {
        let shown = try await show()
        defer { shown.close() }
        let hold = Hold(target: nil, action: nil)
        shown.hold(hold, .began)
        #expect(try await shown.buttonsOfTheNextMovement() == 1)

        try await reconnect(shown) { shown.hold(hold, .ended) }

        #expect(!shown.canvas.touchState.isDragging)
        #expect(try await shown.buttonsOfTheNextMovement() == 0)
    }

    /// The same for the button a deck's trackpad holds.
    @Test func aButtonLetGoOfWhileReconnectingIsNotHeldAfterIt() async throws {
        let shown = try await show()
        defer { shown.close() }
        shown.canvas.setDragAtPointer(true)
        #expect(try await shown.buttonsOfTheNextMovement() == 1)

        try await reconnect(shown) { shown.canvas.setDragAtPointer(false) }

        #expect(try await shown.buttonsOfTheNextMovement() == 0)
    }

    /// Two fingers scroll or zoom, which is decided once for each time they
    /// are put down. Lifted while the connection was being made again, they
    /// were taken to be still there, and the next two did what they had done:
    /// a pinch scrolled.
    @Test func twoFingersLiftedWhileReconnectingAreGone() async throws {
        let shown = try await show()
        defer { shown.close() }
        let fingers = Carry(target: nil, action: nil)
        shown.carry(fingers, .began)
        fingers.move(by: 40)
        shown.carry(fingers, .changed)
        #expect(shown.canvas.touchState.twoFingerMode == .scroll)
        #expect(shown.canvas.touchState.scrollIsActive)

        try await reconnect(shown) { shown.carry(fingers, .ended) }

        #expect(!shown.canvas.touchState.twoFingerStarted)
        #expect(shown.canvas.touchState.twoFingerMode == .undecided)
        #expect(!shown.canvas.touchState.scrollIsActive)
    }
}
#endif
