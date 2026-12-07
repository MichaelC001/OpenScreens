import XCTest
import Foundation
@testable import rootshellVNC
import RFBProtocol

/// One Display showing a display other than the first a Mac announces.
@MainActor
final class ChosenDisplayTests: XCTestCase {
    /// A MacBook's display above a larger external one, the built-in first.
    private let builtInAboveExternal = [
        AppleDisplayInfo(displayIndex: 1, originX: 8, originY: 0, width: 16, height: 8, flags: 0),
        AppleDisplayInfo(displayIndex: 3, originX: 0, originY: 8, width: 32, height: 12, flags: 0),
    ]

    private func session(
        preferring displayID: UInt32?,
        quality: VNCConfiguration.VideoQualityMode = .standard,
        sizing: VNCConfiguration.DisplaySizingMode = .matchClient
    ) -> VNCSession {
        var configuration = VNCConfiguration(
            videoQualityMode: quality,
            displaySizingMode: sizing,
            displayCount: 1,
            displayMode: .oneDisplay)
        configuration.preferredDisplayID = displayID
        return VNCSession(configuration: configuration)
    }

    func testEveryDisplayIsListedInTheOrderAnnounced() async {
        let session = session(preferring: 3)
        await session.updateRemoteDisplayRegions(builtInAboveExternal)
        XCTAssertEqual(session.remoteDisplays, [
            VNCRemoteDisplay(id: 1, frame: CGRect(x: 8, y: 0, width: 16, height: 8)),
            VNCRemoteDisplay(id: 3, frame: CGRect(x: 0, y: 8, width: 32, height: 12)),
        ])
    }

    func testTheChosenDisplayIsTheOneShown() async {
        let session = session(preferring: 3)
        await session.updateRemoteDisplayRegions(builtInAboveExternal)
        // Its place in the whole desktop until the framebuffer is its own.
        XCTAssertEqual(session.presentedFramebufferRegion, CGRect(x: 0, y: 8, width: 32, height: 12))
        XCTAssertEqual(session.shownDisplayPreference, 3)
    }

    func testTheFirstDisplayIsShownWhenTheChosenOneIsGone() async {
        let session = session(preferring: 9)
        await session.updateRemoteDisplayRegions(builtInAboveExternal)
        XCTAssertEqual(session.presentedFramebufferRegion, CGRect(x: 8, y: 0, width: 16, height: 8))
    }

    func testTheFirstDisplayIsShownWhenNoneWasChosen() async {
        let session = session(preferring: nil)
        await session.updateRemoteDisplayRegions(builtInAboveExternal)
        XCTAssertEqual(session.presentedFramebufferRegion, CGRect(x: 8, y: 0, width: 16, height: 8))
    }

    func testHighPerformanceShowsTheFirstDisplayAsBefore() async {
        XCTAssertNil(session(preferring: 3, quality: .adaptive, sizing: .matchClient).shownDisplayPreference)
        XCTAssertNil(session(preferring: 3, quality: .adaptive, sizing: .remoteDisplay).shownDisplayPreference)
        XCTAssertEqual(session(preferring: 3, quality: .fullQuality).shownDisplayPreference, 3)
    }

    func testAllDisplaysTogetherHaveNoDisplayToChoose() {
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            displayCount: 2,
            displayMode: .allDisplaysCombined)
        configuration.preferredDisplayID = 3
        XCTAssertNil(VNCSession(configuration: configuration).shownDisplayPreference)
    }
}
