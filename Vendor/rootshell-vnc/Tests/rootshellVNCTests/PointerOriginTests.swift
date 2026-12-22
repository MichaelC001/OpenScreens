import CoreGraphics
import RFBProtocol
import XCTest
@testable import RFBRendering
@testable import rootshellVNC

/// Where the positions of the pointer are counted from on a Mac whose main
/// display, the first it announces, is to the right of its other one.
@MainActor
final class PointerOriginTests: XCTestCase {
    private let displays = [
        AppleDisplayInfo(displayIndex: 3, originX: 3024, originY: 0, width: 5120, height: 2880, flags: 0),
        AppleDisplayInfo(displayIndex: 1, originX: 0, originY: 458, width: 3024, height: 1964, flags: 0),
    ]

    private func session(
        highPerformance: Bool,
        showing displayMode: VNCConfiguration.DisplayMode = .oneDisplay,
        sizing: VNCConfiguration.DisplaySizingMode = .remoteDisplay,
        framebuffer: (width: UInt16, height: UInt16) = (8144, 2880)
    ) async -> VNCSession {
        var configuration = VNCConfiguration(
            videoQualityMode: highPerformance ? .adaptive : .standard, displayMode: displayMode)
        configuration.displaySizingMode = sizing
        let session = VNCSession(configuration: configuration)
        await session.handleServerInit(ServerInit(
            framebufferWidth: framebuffer.width, framebufferHeight: framebuffer.height,
            pixelFormat: .bgra8888, name: "Mac"))
        session.isHighPerformanceMode = highPerformance
        await session.updateRemoteDisplayRegions(displays)
        return session
    }

    /// The Mac was told to show this display and counts from its corner. With
    /// its place on the desktop added, a click went 3024 pixels too far.
    func testHighPerformanceCountsFromTheDisplayItShows() async {
        let session = await session(highPerformance: true)
        XCTAssertEqual(session.presentedFramebufferSize, CGSize(width: 5120, height: 2880))
        XCTAssertEqual(session.presentedInputOrigin, .zero)
        XCTAssertEqual(session.loginPasswordFocusPoint.x, 2560)
        XCTAssertEqual(session.loginPasswordFocusPoint.y, 1440)

        // The video can have fewer pixels than the display.
        await session.applyAcceptedMediaStreamGeometry(
            VideoFrameGeometry(width: 3840, height: 2160, mediaGeneration: 1))
        XCTAssertEqual(session.presentedInputOrigin, .zero)
        XCTAssertEqual(session.loginPasswordFocusPoint.x, 2560)

        // What it falls back to is a part of the whole desktop.
        session.isHighPerformanceMode = false
        session.framebufferWidth = 8144
        session.framebufferHeight = 2880
        XCTAssertEqual(session.presentedInputOrigin, CGPoint(x: 3024, y: 0))
    }

    func testAllDisplaysAndOnesTheMacMakesStartAtTheirCorner() async {
        let all = await session(highPerformance: true, showing: .allDisplaysCombined)
        XCTAssertEqual(all.presentedInputOrigin, .zero)
        XCTAssertEqual(all.loginPasswordFocusPoint.x, 4072)
        let made = await session(highPerformance: true, sizing: .matchClient)
        XCTAssertEqual(made.presentedInputOrigin, .zero)
    }

    func testAStandardSessionCountsFromTheFramebuffer() async {
        let partOfTheDesktop = await session(highPerformance: false)
        XCTAssertEqual(partOfTheDesktop.presentedInputOrigin, CGPoint(x: 3024, y: 0))
        XCTAssertEqual(partOfTheDesktop.loginPasswordFocusPoint.x, 4072)
        let theDisplayAlone = await session(highPerformance: false, framebuffer: (5120, 2880))
        XCTAssertEqual(theDisplayAlone.presentedInputOrigin, .zero)
        XCTAssertEqual(theDisplayAlone.loginPasswordFocusPoint.x, 2560)
    }
}
