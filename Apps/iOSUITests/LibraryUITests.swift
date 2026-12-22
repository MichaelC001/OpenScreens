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
}
