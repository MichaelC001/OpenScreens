import XCTest

/// Settings, for somebody who goes through them.
@MainActor
final class SettingsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)").path
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// The licenses of what is in the app ask to be passed on whole, so each
    /// has to be there to read, and to leave again.
    func testALicenseIsReadAndLeft() throws {
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let about = app.buttons["About"].firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()

        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "BoringSSL")).firstMatch
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !(entry.exists && entry.isHittable) { app.swipeUp() }
        entry.tap()

        let page = app.navigationBars["BoringSSL"]
        XCTAssertTrue(page.waitForExistence(timeout: 5), "the license did not open")
        let terms = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION"))
        XCTAssertTrue(terms.firstMatch.exists, "the license is not whole")

        // An iPhone Duo has the buttons of a bar at its side, and the library
        // behind this has a way back as well.
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(back, "there is no way back").tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5), "Settings went away")
    }
}
