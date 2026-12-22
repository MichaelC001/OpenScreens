import CoreGraphics
import RFBProtocol
import XCTest
@testable import RFBRendering
@testable import rootshellVNC

/// All Displays of a computer that has more than two. The one with the menu
/// bar is announced first and is in the middle here.
@MainActor
final class AllDisplaysTests: XCTestCase {
    private let three = [
        AppleDisplayInfo(displayIndex: 1, originX: 16, originY: 0, width: 16, height: 8, flags: 0),
        AppleDisplayInfo(displayIndex: 2, originX: 0, originY: 0, width: 16, height: 8, flags: 0),
        AppleDisplayInfo(displayIndex: 3, originX: 32, originY: 0, width: 16, height: 12, flags: 0),
    ]
    private let whole = CGRect(x: 0, y: 0, width: 48, height: 12)

    private func session(
        _ quality: VNCConfiguration.VideoQualityMode,
        showing displays: VNCConfiguration.DisplayMode = .allDisplaysCombined
    ) async -> VNCSession {
        var configuration = VNCConfiguration(videoQualityMode: quality, displayMode: displays)
        configuration.displaySizingMode = .remoteDisplay
        let session = VNCSession(configuration: configuration)
        await session.handleServerInit(ServerInit(
            framebufferWidth: 48, framebufferHeight: 12, pixelFormat: .bgra8888, name: "Mac"))
        await session.updateRemoteDisplayRegions(three)
        return session
    }

    /// The picture was cut off after the second display.
    func testAStandardSessionShowsTheThirdDisplayToo() async {
        let session = await session(.standard)
        XCTAssertEqual(session.presentedFramebufferRegion, whole)
        XCTAssertEqual(session.presentedFramebufferSize, whole.size)
    }

    /// The video is of all the displays together, whatever size it has. It
    /// was drawn in the shape of the first two.
    func testAHighPerformanceSessionIsLaidOutForAllOfThem() async {
        let session = await session(.adaptive)
        session.isHighPerformanceMode = true
        await session.applyAcceptedMediaStreamGeometry(
            VideoFrameGeometry(width: 24, height: 6, mediaGeneration: 1))
        XCTAssertEqual(session.framebufferWidth, 48)
        XCTAssertEqual(session.framebufferHeight, 12)
        XCTAssertEqual(session.presentedVideoDisplayRegions, [whole])
        XCTAssertEqual(session.presentedFramebufferRegion, whole)
    }

    func testOneDisplayIsStillTheFirst() async {
        let session = await session(.standard, showing: .oneDisplay)
        XCTAssertEqual(session.presentedFramebufferRegion, CGRect(x: 16, y: 0, width: 16, height: 8))
    }
}
