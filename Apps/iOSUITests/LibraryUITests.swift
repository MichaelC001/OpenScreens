import RFBTestServer
import UIKit
import XCTest

/// The library and what is opened from it, with a library of samples.
@MainActor
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Quick Connect looked at the clipboard by itself as it opened, for an
    /// address to offer. That has the system ask whether the app may read
    /// what was copied in another, and without leave there was no Paste.
    func testAnAddressCopiedInAnotherAppIsPastedIntoQuickConnect() throws {
        // The test is an app of its own.
        UIPasteboard.general.string = "vnc://studio.local"
        app.launch()
        let quickConnect = app.buttons["Quick Connect"].firstMatch
        XCTAssertTrue(quickConnect.waitForExistence(timeout: 20))
        quickConnect.tap()

        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Quick Connect never opened")
        let paste = app.buttons["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "no way to paste")
        paste.tap()

        let pasted = expectation(
            for: NSPredicate(format: "value == %@", "vnc://studio.local"), evaluatedWith: address)
        wait(for: [pasted], timeout: 5)
        XCTAssertTrue(app.buttons["Connect"].firstMatch.isEnabled)
    }

    /// Whether to connect to the address of a link was asked over the
    /// library, for which the screen of the session went away. It ran on
    /// without one, whatever the answer was, with nowhere to end it from.
    func testALinkIsAskedAboutInFrontOfTheSessionOnScreen() async throws {
        let image = try XCTUnwrap(DemoDesktop.image(width: 800, height: 600))
        let first = RFBTestServer(image: image), second = RFBTestServer(image: image)
        defer {
            first.stop()
            second.stop()
        }
        let ports = (first: try await first.start(), second: try await second.start())
        app.launchEnvironment["OPENSCREENS_CONNECT"] = "vnc://127.0.0.1:\(ports.first)"
        app.launchEnvironment["OPENSCREENS_KIND"] = "linux"
        app.launch()
        let isConnected = await first.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(isConnected, "the app never connected")
        let screen = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "the remote screen never appeared")

        let link = try XCTUnwrap(URL(string: "openscreens://127.0.0.1:\(ports.second)?kind=linux"))
        let question = app.alerts.firstMatch
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        XCTAssertTrue(screen.exists, "the question took the session's screen away")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(screen.exists)
        XCTAssertFalse(first.events.contains(.disconnected))
        XCTAssertFalse(second.events.contains(.connected))

        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        question.buttons["Connect"].tap()
        let hasMoved = await second.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(hasMoved, "the app never connected to the link's address")
        let hasEnded = await first.waitForEvents(timeout: .seconds(5)) { $0.contains(.disconnected) }
        XCTAssertTrue(hasEnded, "the session before is still running")
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        let isDrawn = await showsAPicture()
        XCTAssertTrue(isDrawn, "the new session's screen stayed black")
    }

    /// Waits for something other than black in the middle of the screen.
    private func showsAPicture() async -> Bool {
        for _ in 0..<20 {
            var middle: [UInt8] = [0, 0, 0, 0]
            if let picture = XCUIScreen.main.screenshot().image.cgImage {
                let context = CGContext(
                    data: &middle, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(picture, in: CGRect(
                    x: -picture.width / 2, y: -picture.height / 2, width: picture.width, height: picture.height))
            }
            if middle[..<3].contains(where: { $0 > 40 }) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
}
