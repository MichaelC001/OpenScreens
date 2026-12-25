import XCTest

/// The star on GitHub, on iPhone and iPad: a line in Settings, and nothing
/// that comes by itself. The Mac app asks for one once it has been of use. An
/// app from the App Store may ask for a rating only the way Apple provides,
/// and a card of its own could be taken for that.
@MainActor
final class SupportUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        // A library of its own with something in it, and the question due.
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        app.launchEnvironment["OPENSCREENS_SUPPORT"] = "ask"
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testNothingIsAskedFor() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["Mac Studio"].waitForExistence(timeout: 20), "the library never appeared")
        XCTAssertFalse(app.buttons["Star on GitHub"].waitForExistence(timeout: 3), "a star is asked for")
        XCTAssertFalse(app.buttons["Not Now"].exists)
    }

    func testTheStarInSettingsLeavesForTheProjectsPage() throws {
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let star = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Star OpenScreens on GitHub")).firstMatch
        XCTAssertTrue(star.waitForExistence(timeout: 5), "Settings has no star")

        star.tap()

        // The project's page opens in the browser, outside the app.
        let browser = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(browser.wait(for: .runningForeground, timeout: 20), "the browser never opened")

        app.activate()
        app.buttons["Done"].tap()
        XCTAssertTrue(star.waitForNonExistence(timeout: 5), "Done left Settings on show")
        XCTAssertTrue(app.staticTexts["Mac Studio"].exists)
    }
}
