import XCTest

/// The computer that is in the app, for somebody who has just installed it
/// and has no other.
@MainActor
final class DemoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // A library with nothing in it.
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)").path
        app.launchEnvironment["OPENSCREENS_SILENT"] = "1"
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private var offer: XCUIElement { app.buttons["Try the Demo Computer"].firstMatch }

    /// The demo's screen, once there is a picture on it.
    private func screen() async throws -> XCUIElement {
        let screen = app.descendants(matching: .any)["Screen of Demo Computer"].firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "the demo never opened")
        try await Task.sleep(for: .seconds(1))
        return screen
    }

    /// Once they have been put away, which they are a few seconds after the
    /// session has opened. In a strip beside the picture they stay.
    private func showControls() {
        let handle = app.buttons["Show Controls"].firstMatch
        if handle.waitForExistence(timeout: 5), handle.isHittable { handle.tap() }
    }

    private func disconnect() {
        showControls()
        app.buttons["Disconnect"].firstMatch.tap()
    }

    func testItIsOpenedFromAnEmptyLibraryAndLeavesNothingInIt() async throws {
        app.launch()
        XCTAssertTrue(offer.waitForExistence(timeout: 20), "an empty library does not offer the demo")
        offer.tap()
        let screen = try await screen()

        // The middle one of the buttons at the bottom opens a program.
        let before = screen.screenshot().pngRepresentation
        screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotEqual(screen.screenshot().pngRepresentation, before, "a tap did nothing")

        disconnect()
        XCTAssertTrue(offer.waitForExistence(timeout: 10), "the library is not as it was")
        XCTAssertFalse(app.staticTexts["Demo Computer"].exists)
    }

    /// The controls are shown as a session opens and put away after a few
    /// seconds. A menu somebody had opened from them by then went with them.
    func testAMenuOpenedAtOnceStaysOpen() async throws {
        app.launch()
        XCTAssertTrue(offer.waitForExistence(timeout: 20))
        offer.tap()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let item = app.buttons["Take Screenshot"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu never opened")
        try await Task.sleep(for: .seconds(6))
        XCTAssertTrue(item.exists, "the menu was closed under whoever was reading it")
    }

    /// The system offers to put a picture among someone's photos only for an
    /// app that says what it does there, and leaves it out without a word.
    func testAScreenshotCanBeKeptAmongThePhotos() async throws {
        app.launch()
        XCTAssertTrue(offer.waitForExistence(timeout: 20))
        offer.tap()
        _ = try await screen()
        showControls()
        app.buttons["More"].firstMatch.tap()
        let take = app.buttons["Take Screenshot"].firstMatch
        XCTAssertTrue(take.waitForExistence(timeout: 5))
        take.tap()
        let save = app.descendants(matching: .any)["Save Image"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), "it cannot be saved to Photos")
    }

    /// Whoever has computers of their own finds it in Settings.
    func testItIsOpenedFromSettings() async throws {
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        for _ in 0..<4 where !(offer.exists && offer.isHittable) { app.swipeUp() }
        offer.tap()
        _ = try await screen()
        disconnect()
        XCTAssertTrue(app.staticTexts["Mac Studio"].waitForExistence(timeout: 10))
    }
}
