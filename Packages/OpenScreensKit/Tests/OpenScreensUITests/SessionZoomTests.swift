import CoreGraphics
import Observation
import OpenScreensCore
import Synchronization
import Testing
@testable import OpenScreensUI

/// What a session's menus are told about zooming.
struct SessionZoomTests {

    private func session() throws -> RemoteSession {
        let session = try SessionTesting.model().sessions.open(SessionTesting.computer(port: 5900))
        session.viewport.viewSize = CGSize(width: 640, height: 400)
        session.viewport.contentSize = CGSize(width: 1280, height: 800)
        return session
    }

    @Test func aSessionSaysWhetherItIsZoomed() throws {
        let session = try session()
        #expect(!session.isZoomed)
        session.viewport.magnify(by: 2, around: CGPoint(x: 320, y: 200))
        #expect(session.isZoomed)
        session.viewport.reset()
        #expect(!session.isZoomed)
    }

    /// Reset Zoom is there to be chosen while the picture is zoomed. The
    /// menus asked the viewport, which every step of a pan changes, and were
    /// all made anew for each.
    @Test func panningAZoomedPictureLeavesTheMenuAsItIs() throws {
        let session = try session()
        session.viewport.magnify(by: 3, around: CGPoint(x: 320, y: 200))
        let news = Mutex(0)
        withObservationTracking {
            _ = ScalingMenuItems(session: session).body
        } onChange: {
            news.withLock { $0 += 1 }
        }

        for _ in 0..<10 {
            session.viewport.pan(by: CGSize(width: 1, height: 0))
        }
        var count = news.withLock { $0 }
        #expect(count == 0)

        session.viewport.reset()
        count = news.withLock { $0 }
        #expect(count == 1)
    }
}
